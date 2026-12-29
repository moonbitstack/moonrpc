// Thrift's service layer: a processor that reads a CALL and writes a REPLY, and a
// client request that goes the other way over any `Transport`. Both are written against
// `Protocol`, so a service works the same over the binary and the compact protocol.

///|
/// The largest framed body this library will accept, in octets.
pub let max_frame : Int32 = 16 * 1024 * 1024

///|
/// The length of the message at the start of `input`, or `None` when it is not all there yet.
///
/// A transport that puts no length in front of its messages — Apache's unframed and buffered
/// ones, and the zlib stream — has to find where a message ends by reading it. A reader that
/// grows a buffer until a whole message parses, then hands exactly that slice on, never has to
/// guess, and a message that is only half arrived is a `Truncated` rather than a bad parse.
pub fn message_len(
  proto : &Protocol,
  input : Bytes,
) -> Int32? raise ThriftError {
  proto.reset(input)
  let walked : Result[Unit, ThriftError] = Ok(walk_one(proto)) catch {
    e => Err(e)
  }
  match walked {
    Ok(_) => Some(proto.consumed())
    // Not all there yet, which is what a growing buffer is looking for. Anything else is a
    // message this protocol cannot read, and the caller has to decide what that means.
    Err(Truncated) => None
    Err(other) => raise other
  }
}

///|
fn walk_one(proto : &Protocol) -> Unit raise ThriftError {
  ignore(proto.read_message_begin())
  proto.read_struct_begin()
  for ;; {
    let (field_type, _) = proto.read_field_begin()
    if field_type == type_stop {
      break
    }
    skip(proto, field_type)
  }
  proto.read_struct_end()
  proto.read_message_end()
}

///|
/// One framed round trip: a body out, a body back — and, for a method declared `oneway`,
/// a body out and nothing back. The native driver puts a length prefix on it; an in-memory
/// transport can carry the bytes directly.
///
/// `send` is separate from `round_trip` because a oneway call has no reply to wait for: a
/// transport that waited for one would hang until the peer closed, and a transport that
/// invented an empty reply would leave the caller reading a frame that never comes.
pub(open) trait Transport {
  async fn round_trip(Self, Bytes) -> Bytes raise ThriftError
  /// Write one body and return, for a method that answers nothing.
  async fn send(Self, Bytes) -> Unit raise ThriftError
}

///|
/// One method: read its arguments from the protocol, write its result fields (field 0
/// for a success value).
pub type Method = (&Protocol) -> Unit raise ThriftError

///|
/// A dispatcher over method names, one `Method` each, and the names that answer nothing.
pub(all) struct Processor {
  methods : Map[String, Method]
  oneway : Set[String]
}

///|
pub fn Processor::new() -> Processor {
  { methods: Map([]), oneway: Set([]), }
}

///|
/// Register `handler` under `name`, the Thrift method name on the wire.
pub fn Processor::add(
  self : Processor,
  name : String,
  handler : Method,
) -> Unit {
  self.methods[name] = handler
}

///|
/// Register a method the IDL declares `oneway`: it runs, and no REPLY goes back.
///
/// The message kind alone cannot say this. Apache Thrift's Go client sends a ONEWAY call
/// as an ordinary CALL and simply never reads an answer, so a server that replies to one
/// leaves an unread frame on the connection and every later reply is off by one. The flag
/// belongs to the method, which is where the IDL puts it, not to the call.
pub fn Processor::add_oneway(
  self : Processor,
  name : String,
  handler : Method,
) -> Unit {
  self.methods[name] = handler
  self.oneway.insert(name)
}

///|
/// Answer one CALL frame. A method that is not registered gets a
/// `TApplicationException` with `UNKNOWN_METHOD`, as Apache Thrift's processors do. A
/// ONEWAY call is run and answered with no bytes.
///
/// A handler that fails is not a closed connection: the frame it was building is
/// dropped and the caller gets a `TApplicationException` carrying the message, which is
/// what an Apache Thrift processor does with a `TException` raised out of a handler.
pub fn Processor::process(
  self : Processor,
  proto : &Protocol,
  frame : Bytes,
) -> Bytes raise ThriftError {
  proto.reset(frame)
  let (name, kind, seqid) = proto.read_message_begin()
  if kind != message_call && kind != message_oneway {
    raise BadType(kind)
  }
  proto.read_struct_begin()
  if kind == message_oneway || self.oneway.contains(name) {
    match self.methods.get(name) {
      Some(handler) => handler(proto) catch { _ => () }
      None => ()
    }
    return b""
  }
  match self.methods.get(name) {
    Some(handler) => {
      proto.write_message_begin(name, message_reply, seqid)
      proto.write_struct_begin(name + "_result")
      let mut failure : String? = None
      handler(proto) catch {
        // An `Application` carries the message an Apache Thrift processor would have
        // put in the TApplicationException; anything else is described by its repr.
        e =>
          failure = Some(
            match e {
              Application(message) => message
              other => other.to_string()
            },
          )
      }
      match failure {
        None => {
          proto.write_field_stop()
          proto.write_struct_end()
          proto.write_message_end()
          proto.output()
        }
        Some(message) => {
          // The half-written result struct is dropped, not patched: a reply is either a
          // result or an exception, and the exception's header has to come first.
          proto.reset(b"")
          application_exception(proto, name, seqid, message, internal_error)
        }
      }
    }
    None => {
      proto.reset(b"")
      application_exception(
        proto,
        name,
        seqid,
        "unknown method: " + name,
        unknown_method,
      )
    }
  }
}

// `TApplicationException`'s type codes, as Apache Thrift numbers them.

///|
let unknown_method : Int32 = 1

///|
let internal_error : Int32 = 6

///|
/// A REPLY that failed instead of answering: `TApplicationException` with its message in
/// field 1 and its type in field 2, framed as an EXCEPTION message.
fn application_exception(
  proto : &Protocol,
  name : String,
  seqid : Int32,
  message : String,
  type_ : Int32,
) -> Bytes {
  proto.write_message_begin(name, message_exception, seqid)
  proto.write_struct_begin("TApplicationException")
  proto.write_field_begin(type_string, 1)
  proto.write_string(message)
  proto.write_field_begin(type_i32, 2)
  proto.write_i32(type_)
  proto.write_field_stop()
  proto.write_struct_end()
  proto.write_message_end()
  proto.output()
}

///|
/// Send one CALL and leave `proto` positioned inside its result struct.
pub async fn[T : Transport] request(
  transport : T,
  proto : &Protocol,
  name : String,
  seqid : Int32,
  args : (&Protocol) -> Unit raise ThriftError,
) -> Unit raise ThriftError {
  proto.reset(b"")
  proto.write_message_begin(name, message_call, seqid)
  proto.write_struct_begin(name + "_args")
  args(proto)
  proto.write_field_stop()
  proto.write_struct_end()
  proto.write_message_end()
  let reply = transport.round_trip(proto.output())
  proto.reset(reply)
  let (_, kind, _) = proto.read_message_begin()
  proto.read_struct_begin()
  if kind == message_exception {
    let mut message = "thrift application exception"
    for ;; {
      let (field_type, field_id) = proto.read_field_begin()
      if field_type == type_stop {
        break
      }
      if field_id == 1 && field_type == type_string {
        message = proto.read_string()
      } else {
        skip(proto, field_type)
      }
    }
    raise Application(message)
  }
  if kind != message_reply {
    raise BadType(kind)
  }
}
