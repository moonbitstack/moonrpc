///|
/// The same, compressed: one inflater and one deflater for the whole connection, because that
/// is the state a zlib stream carries from one message to the next.
async fn[P : @thrift.Protocol] serve_zlib(
  conn : @tcp.Conn,
  processor : @thrift.Processor,
  make : () -> P,
) -> Unit raise @thrift.ThriftError {
  let proto : &@thrift.Protocol = make()
  let inflater = ZlibIn::new()
  let deflater = ZlibOut::new()
  for ;; {
    let chunk = conn.read_some() catch { _ => break }
    let bytes = match chunk {
      None => break
      Some(bytes) => bytes
    }
    if bytes.length() == 0 {
      break
    }
    for message in inflater.feed(bytes) {
      let reply = processor.process(proto, message)
      if reply.length() > 0 {
        conn.write(deflater.write(reply)) catch {
          _ => break
        }
      }
    }
  }
}

///|
/// One POST per call: the body is one message and the answer is one message. A kept-alive
/// connection goes round again, which is what Apache's Go client does with its `net/http`
/// connection.
async fn[P : @thrift.Protocol] serve_http(
  conn : @tcp.Conn,
  processor : @thrift.Processor,
  make : () -> P,
) -> Unit raise @thrift.ThriftError {
  let proto : &@thrift.Protocol = make()
  // The state machine has to be handed the first octets before it can be asked what they are.
  let first = conn.read_some() catch { _ => return }
  let opening = match first {
    None => return
    Some(bytes) => bytes
  }
  if opening.length() == 0 {
    return
  }
  let http = @http1.Conn::new(@http1.Role::Server)
  http.receive(opening[:]) catch {
    _ => raise @thrift.Malformed("the request did not parse")
  }
  let body = @buffer.Buffer()
  let mut head : @http1.Request? = None
  for ;; {
    let event = http.next() catch {
      // A head that does not parse ends the connection: there is no request to answer.
      _ => raise @thrift.Malformed("the request did not parse")
    }
    match event {
      @http1.Event::Request(request) => {
        head = Some(request)
        body.reset()
      }
      @http1.Event::Data(bytes) => body.write_bytesview(bytes)
      @http1.Event::End(_trailers) => {
        let request = match head {
          None => break
          Some(request) => request
        }
        let reply = processor.process(proto, body.to_bytes()) catch { _ => b"" }
        let answer = @http1.Response::of(
          200,
          fields=[{ name: b"content-type", value: b"application/x-thrift", }],
          body=@http1.Body::Sized(reply.length()),
        )
        conn.write(http.send(@http1.Event::Response(answer))) catch {
          _ => break
        }
        if reply.length() > 0 {
          conn.write(http.send(@http1.Event::Data(reply))) catch {
            _ => break
          }
        }
        conn.write(http.send(@http1.Event::End([]))) catch {
          _ => break
        }
        head = None
        if request.keep_alive {
          http.start_next() catch {
            _ => break
          }
        } else {
          break
        }
      }
      @http1.Event::NeedData => {
        let chunk = conn.read_some() catch { _ => break }
        let bytes = match chunk {
          None => break
          Some(bytes) => bytes
        }
        if bytes.length() == 0 {
          break
        }
        http.receive(bytes[:]) catch {
          _ => break
        }
      }
      _ => break
    }
  }
}

// -- the client -------------------------------------------------------------

///|
/// Send one message over `wire` and take the reply, for a transport that has no framing.
pub async fn ThriftClient::exchange(
  self : ThriftClient,
  body : Bytes,
) -> Bytes raise @thrift.ThriftError {
  match self.wire {
    Framed => {
      self.conn.write(@thrift.frame(body)) catch {
        _ => raise @thrift.Truncated
      }
      let head = self.conn.read_exactly(4) catch {
        _ => raise @thrift.Truncated
      }
      let len = @thrift.frame_len(head)
      if len < 0 || len > @thrift.max_frame {
        raise @thrift.Application("frame too large")
      }
      self.conn.read_exactly(len) catch {
        _ => raise @thrift.Truncated
      }
    }
    Buffered => {
      self.conn.write(body) catch {
        _ => raise @thrift.Truncated
      }
      self.read_message()
    }
    Zlib => {
      let compressed = match self.zlib_out {
        Some(deflater) => deflater.write(body)
        None => raise @thrift.Malformed("this client has no compressor")
      }
      self.conn.write(compressed) catch {
        _ => raise @thrift.Truncated
      }
      self.read_message()
    }
    Http => self.post(body)
  }
}

///|
/// Read until the buffer holds one whole message, then hand exactly that over.
async fn ThriftClient::read_message(
  self : ThriftClient,
) -> Bytes raise @thrift.ThriftError {
  // A compressed chunk may carry more than one message; the ones not claimed yet wait here.
  if self.ready.length() > 0 {
    return self.ready.remove(0)
  }
  for ;; {
    if self.ready.length() > 0 {
      return self.ready.remove(0)
    }
    let data = self.pending.to_bytes()
    let length = @thrift.message_len(self.proto, data)
    match length {
      Some(length) => {
        let message = data[0:length].to_owned()
        let rest = data[length:].to_owned()
        self.pending.reset()
        self.pending.write_bytesview(rest)
        return message
      }
      None => {
        let chunk = self.conn.read_some() catch { _ => raise @thrift.Truncated }
        let bytes = match chunk {
          None => raise @thrift.Truncated
          Some(bytes) => bytes
        }
        if bytes.length() == 0 {
          raise @thrift.Truncated
        }
        match self.zlib_in {
          Some(inflater) => {
            let messages = inflater.feed(bytes)
            for message in messages {
              self.ready.push(message)
            }
          }
          None => self.pending.write_bytesview(bytes)
        }
      }
    }
  }
}

///|
/// One call as a POST: the message is the body, and the reply is the body that comes back.
async fn ThriftClient::post(
  self : ThriftClient,
  body : Bytes,
) -> Bytes raise @thrift.ThriftError {
  let http = @http1.Conn::new(@http1.Role::Client)
  let request = @http1.Request::of(
    "POST",
    "/",
    fields=[
      @header.Header::of("host", self.host),
      @header.Header::of("content-type", "application/x-thrift"),
      @header.Header::of("accept", "application/x-thrift"),
    ],
    body=@http1.Body::Sized(body.length()),
  )
  self.conn.write(http.send(@http1.Event::Request(request))) catch {
    _ => raise @thrift.Truncated
  }
  if body.length() > 0 {
    self.conn.write(http.send(@http1.Event::Data(body))) catch {
      _ => raise @thrift.Truncated
    }
  }
  self.conn.write(http.send(@http1.Event::End([]))) catch {
    _ => raise @thrift.Truncated
  }
  let answer = @buffer.Buffer()
  for ;; {
    let event = http.next() catch { _ => raise @thrift.Truncated }
    match event {
      // The status is not the protocol's business: Apache's client reads the body whether the
      // status was 200 or not, and the body is where an exception would arrive.
      @http1.Event::Response(_response) => ()
      @http1.Event::Data(bytes) => answer.write_bytesview(bytes)
      @http1.Event::End(_trailers) => break
      @http1.Event::NeedData => {
        let chunk = self.conn.read_some() catch { _ => raise @thrift.Truncated }
        let bytes = match chunk {
          None => raise @thrift.Truncated
          Some(bytes) => bytes
        }
        if bytes.length() == 0 {
          raise @thrift.Truncated
        }
        http.receive(bytes[:]) catch {
          _ => raise @thrift.Truncated
        }
      }
      _ => break
    }
  }
  answer.to_bytes()
}
