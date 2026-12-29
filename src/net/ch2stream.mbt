///|
/// Answer a GET call in one go. The reply is a unary one, so its head carries the status and
/// its body follows in DATA frames that respect the peer's window; the last one closes the
/// stream.
async fn write_h2_get(
  conn : @tcp.Conn,
  encoder : @hpack.Encoder,
  call : H2Call,
  answer : @connect.Response,
) -> Unit {
  let fields : Array[@header.Header] = [
    { name: b":status", value: @utf8.encode(answer.status.to_string()), },
  ]
  for h in answer.headers {
    fields.push(h)
  }
  conn.write(
    @http2.Frame::Headers(
      stream_id=call.id,
      fragment=encoder.encode(lower_fields(fields)),
      end_stream=answer.body.length() == 0,
      end_headers=true,
      priority=None,
      padding=0,
    ).encode(),
  )
  let mut sent = 0
  while sent < answer.body.length() {
    let room = if call.window < @wire.default_max_frame_size {
      call.window
    } else {
      @wire.default_max_frame_size
    }
    if room <= 0 {
      break
    }
    let left = answer.body.length() - sent
    let size = if left < room { left } else { room }
    let last = sent + size >= answer.body.length()
    conn.write(
      @http2.Frame::Data(
        stream_id=call.id,
        data=answer.body[sent:sent + size].to_owned(),
        end_stream=last,
        padding=0,
      ).encode(),
    )
    sent = sent + size
    call.window = call.window - size
  }
  call.head_sent = true
  call.end_sent = true
}

///|
/// Hand one piece of the request body to the dispatch and write what it answers now.
async fn feed_h2_call(
  conn : @tcp.Conn,
  encoder : @hpack.Encoder,
  call : H2Call,
  data : Bytes,
) -> Unit {
  if call.end_sent {
    return
  }
  match call.session {
    Some(session) =>
      if session.streaming() && !session.refused() {
        let reply = session.feed(data)
        if reply.length() > 0 {
          call.pending.write_bytesview(reply)
          flush_h2(conn, encoder, call) catch {
            _ => ()
          }
        }
      } else {
        // A unary call is answered once its body has arrived, so nothing leaves yet.
        ignore(session.feed(data))
      }
    None => ()
  }
}

///|
/// End the call: write the head if it is still owed, then the rest of the body.
async fn finish_h2_call(
  conn : @tcp.Conn,
  encoder : @hpack.Encoder,
  call : H2Call,
) -> Unit {
  if call.end_sent {
    return
  }
  match call.session {
    None => {
      // Headers that never decoded: the stream is closed without an answer.
      conn.write(
        @http2.Frame::RstStream(
          stream_id=call.id,
          error_code=@http2.error_internal_error,
        ).encode(),
      )
      call.end_sent = true
    }
    Some(session) => {
      let answer = session.finish()
      if !call.head_sent {
        let fields : Array[@header.Header] = [
          { name: b":status", value: @utf8.encode(answer.status.to_string()), },
        ]
        for h in answer.headers {
          fields.push(h)
        }
        conn.write(
          @http2.Frame::Headers(
            stream_id=call.id,
            fragment=encoder.encode(lower_fields(fields)),
            end_stream=answer.body.length() == 0,
            end_headers=true,
            priority=None,
            padding=0,
          ).encode(),
        )
        call.head_sent = true
        if answer.body.length() == 0 {
          call.end_sent = true
          return
        }
      }
      if answer.body.length() > 0 {
        call.pending.write_bytesview(answer.body)
      }
      call.want_end = true
      flush_h2(conn, encoder, call) catch {
        _ => ()
      }
    }
  }
}

///|
/// Write as much of the pending reply as the peer's window allows, ending the stream on the last
/// frame once there is nothing left to send.
async fn flush_h2(
  conn : @tcp.Conn,
  encoder : @hpack.Encoder,
  call : H2Call,
) -> Unit {
  if call.end_sent {
    return
  }
  // The reply headers go out with the first envelope, not before it: a handler sets them while
  // it reads the request.
  if !call.head_sent {
    match call.session {
      Some(session) =>
        if !session.streaming() || session.refused() {
          return
        } else {
          let answer = session.head()
          let fields : Array[@header.Header] = [
            { name: b":status", value: b"200", },
          ]
          for h in answer.headers {
            fields.push(h)
          }
          conn.write(
            @http2.Frame::Headers(
              stream_id=call.id,
              fragment=encoder.encode(lower_fields(fields)),
              end_stream=false,
              end_headers=true,
              priority=None,
              padding=0,
            ).encode(),
          )
          call.head_sent = true
        }
      None => return
    }
  }
  for ;; {
    let pending = call.pending.to_bytes()
    if pending.length() == 0 {
      if call.want_end {
        conn.write(
          @http2.Frame::Data(
            stream_id=call.id,
            data=b"",
            end_stream=true,
            padding=0,
          ).encode(),
        )
        call.end_sent = true
        call.want_end = false
      }
      return
    }
    if call.window <= 0 {
      // Nothing may be sent until the peer credits more; the read loop will see its
      // WINDOW_UPDATE and call back here.
      return
    }
    let room = if call.window > @wire.default_max_frame_size {
      @wire.default_max_frame_size
    } else {
      call.window
    }
    let stop = if pending.length() - 0 < room { pending.length() } else { room }
    let piece = pending[0:stop].to_owned()
    let rest = pending[stop:].to_owned()
    call.pending.reset()
    call.pending.write_bytesview(rest)
    let last = call.want_end && call.pending.to_bytes().length() == 0
    conn.write(
      @http2.Frame::Data(
        stream_id=call.id,
        data=piece,
        end_stream=last,
        padding=0,
      ).encode(),
    )
    call.window = call.window - stop
    if last {
      call.end_sent = true
      call.want_end = false
    }
  }
}
