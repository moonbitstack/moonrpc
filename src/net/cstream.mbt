// The two transports that keep a Connect request body open across calls. A one-shot POST
// writes the whole body and then reads; these write the request head first and take each
// envelope as it is produced, so a caller can close its send side, read an answer, or cancel
// at any point. Cancellation is real: HTTP/1.1 drops the socket mid-chunk, and HTTP/2 sends
// RST_STREAM with CANCEL, which is what a reference server observes as a cancelled call.

///|
/// The HTTP/2 reason code for "the caller gave up".
let h2_cancel : Int32 = 8

///|
/// An HTTP/1.1 request kept open with chunked transfer encoding.
pub(all) struct Http1StreamTransport {
  host : String
  port : Int32
  tls : @tls.Client?
  conn : Ref[@tcp.Conn?]
  http : Ref[@http1.Conn?]
  status : Ref[Int32]
  fields : Ref[Array[@header.Header]]
  cancelled : Ref[Bool]
  reply_end : Ref[Bool]
  closed : Ref[Bool]
}

///|
pub fn Http1StreamTransport::new(
  host : String,
  port : Int32,
) -> Http1StreamTransport {
  {
    host,
    port,
    tls: None,
    conn: Ref(None),
    http: Ref(None),
    status: Ref(0),
    fields: Ref([]),
    cancelled: Ref(false),
    reply_end: Ref(false),
    closed: Ref(false),
  }
}

///|

///|
pub fn Http1StreamTransport::secure(
  host : String,
  port : Int32,
  tls : @tls.Client,
) -> Http1StreamTransport {
  let plain = Http1StreamTransport::new(host, port)
  { ..plain, tls: Some(tls), }
}

///|
pub impl @connect.StreamTransport for Http1StreamTransport with fn open(
  self,
  path,
  content,
  headers,
) {
  ignore(content)
  let conn = @tcp.dial(self.host, port=self.port, tls?=self.tls)
  self.conn.val = Some(conn)
  self.http.val = Some(@http1.Conn::new(@http1.Role::Client))
  let mut text = "POST " + path + " HTTP/1.1\r\nHost: " + self.host + "\r\n"
  for h in headers {
    if @utf8.decode_lossy(h.name).to_lower() != "content-length" {
      text = text +
        @utf8.decode_lossy(h.name) +
        ": " +
        @utf8.decode_lossy(h.value) +
        "\r\n"
    }
  }
  // No length in front: each `send` is one chunk, and the body ends only when `end` writes
  // the last one. A cancellation simply never writes it.
  text = text + "Transfer-Encoding: chunked\r\n\r\n"
  conn.write(@utf8.encode(text))
}

///|
pub impl @connect.StreamTransport for Http1StreamTransport with fn send(
  self,
  bytes,
) {
  if self.cancelled.val {
    return
  }
  match self.conn.val {
    Some(conn) => conn.write(@http1.chunk(bytes[:]))
    None => ()
  }
}

///|
pub impl @connect.StreamTransport for Http1StreamTransport with fn end(self) {
  if self.cancelled.val {
    return
  }
  match self.conn.val {
    Some(conn) => conn.write(@http1.last_chunk())
    None => ()
  }
}

///|
pub impl @connect.StreamTransport for Http1StreamTransport with fn cancel(self) {
  if self.cancelled.val {
    return
  }
  self.cancelled.val = true
  match self.conn.val {
    Some(conn) => conn.close()
    None => ()
  }
  self.closed.val = true
}

///|
pub impl @connect.StreamTransport for Http1StreamTransport with fn read(self) {
  if self.cancelled.val || self.reply_end.val {
    return None
  }
  let http = match self.http.val {
    Some(http) => http
    None => return None
  }
  for ;; {
    let event = http.next() catch { _ => return None }
    match event {
      @http1.Event::Response(response) => {
        self.status.val = response.status
        self.fields.val = []
        for f in response.fields {
          self.fields.val.push(f)
        }
      }
      @http1.Event::Data(bytes) => return Some(bytes)
      @http1.Event::End(_extra) => {
        self.reply_end.val = true
        return None
      }
      @http1.Event::NeedData => {
        let more = match self.conn.val {
          Some(conn) => conn.read_some() catch { _ => None }
          None => None
        }
        match more {
          Some(chunk) =>
            if chunk.length() == 0 {
              self.reply_end.val = true
              return None
            } else {
              http.receive(chunk[:]) catch {
                _ => return None
              }
            }
          None => {
            self.reply_end.val = true
            return None
          }
        }
      }
      _ => {
        self.reply_end.val = true
        return None
      }
    }
  }
}

///|
pub impl @connect.StreamTransport for Http1StreamTransport with fn head(self) {
  (self.status.val, self.fields.val)
}

///|
pub impl @connect.StreamTransport for Http1StreamTransport with fn close(self) {
  if self.closed.val {
    return
  }
  self.closed.val = true
  match self.conn.val {
    Some(conn) => conn.close()
    None => ()
  }
}

///|
pub extend Http1StreamTransport with @connect.StreamTransport::{
  open,
  send,
  end,
  cancel,
  read,
  head,
  close,
}

///|
/// An HTTP/2 request kept open as one stream, cancelled with RST_STREAM.
pub(all) struct Http2StreamTransport {
  host : String
  port : Int32
  tls : @tls.Client?
  conn : Ref[@tcp.Conn?]
  encoder : Ref[@hpack.Encoder?]
  decoder : Ref[@hpack.Decoder?]
  window : Ref[Int32]
  status : Ref[Int32]
  fields : Ref[Array[@header.Header]]
  cancelled : Ref[Bool]
  reply_end : Ref[Bool]
  closed : Ref[Bool]
}

///|
pub fn Http2StreamTransport::new(
  host : String,
  port : Int32,
) -> Http2StreamTransport {
  {
    host,
    port,
    tls: None,
    conn: Ref(None),
    encoder: Ref(None),
    decoder: Ref(None),
    window: Ref(65535),
    status: Ref(0),
    fields: Ref([]),
    cancelled: Ref(false),
    reply_end: Ref(false),
    closed: Ref(false),
  }
}

///|

///|
pub fn Http2StreamTransport::secure(
  host : String,
  port : Int32,
  tls : @tls.Client,
) -> Http2StreamTransport {
  let plain = Http2StreamTransport::new(host, port)
  { ..plain, tls: Some(tls), }
}
