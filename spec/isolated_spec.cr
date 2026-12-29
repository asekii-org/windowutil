require "./input_rig"

private CLIPBOARD = MockCompositor::INPUT.merge({"wl_data_device_manager" => 3_u32})
private UTF8      = "text/plain;charset=utf-8"

# Runs *app* on a thread of its own while the block runs.
private def isolated(app : WindowUtil::Window::App, &) : Nil
  stop = Atomic(Bool).new(false)
  thread = Fiber::ExecutionContext::Isolated.new("app") do
    until stop.get
      app.step(50.milliseconds, idle: true)
    end
  end
  begin
    yield
  ensure
    stop.set(true)
    thread.wait
  end
end

# Reads all of *pipe* without letting any other fiber of this thread run.
private def read_blocking(pipe : IO::FileDescriptor, limit : Time::Span) : String?
  bytes = IO::Memory.new
  buffer = Bytes.new(65536)
  deadline = Time.instant + limit
  loop do
    left = (deadline - Time.instant).total_milliseconds.to_i
    return if left <= 0
    poll = WindowUtil::Wayland::LibPoll::PollFd.new(fd: pipe.fd, events: 1_i16)
    next unless WindowUtil::Wayland::LibPoll.poll(pointerof(poll), 1, left) > 0
    count = LibC.read(pipe.fd, buffer, buffer.size)
    return bytes.to_s if count == 0
    bytes.write(buffer[0, count]) if count > 0
  end
end

# Yields an app that owns the clipboard with *content*, and the reading end of a
# pipe through which another program has asked for it.
private def with_request(content : String, &) : Nil
  with_app(MockCompositor::CORE.merge(MockCompositor::SCALING).merge(CLIPBOARD)) do |app, mock|
    rig = Rig.new(app, mock)
    done = run_app(app)
    mock.wait("wl_surface.commit", 2)
    rig.seat(1_u32)
    rig.enter_pointer(serial: 5)
    rig.pointer(3, 9, 0, 0x110, 1)
    rig.pointer(5)
    rig.wait_events(2)
    app.seats.first.clipboard.not_nil!.copy(content).should be_true
    mock.settle
    app.stop
    finish_app(done)

    reader, writer = IO.pipe(read_blocking: false, write_blocking: true)
    rig.hand(mock.object("wl_data_source"), 1, writer, UTF8)
    writer.close
    yield app, reader
    reader.close
  end
end

# Holds up every fiber of this thread.
private def block_thread(milliseconds : Int32) : Nil
  WindowUtil::Wayland::LibPoll.poll(Pointer(WindowUtil::Wayland::LibPoll::PollFd).null, 0, milliseconds)
end

describe "an app in an isolated execution context" do
  {"hello", "x" * 1_000_000}.each do |content|
    it "sends #{content.bytesize} copied bytes while the default context is blocked" do
      with_request(content) do |app, reader|
        isolated(app) { read_blocking(reader, 3.seconds).should eq(content) }
      end
    end
  end

  it "gives up on a program that stops reading" do
    with_request("x" * 1_000_000) do |app, reader|
      app.transfers.timeout = 50.milliseconds
      isolated(app) do
        block_thread(400)
        read_blocking(reader, 3.seconds).not_nil!.bytesize.should be < 1_000_000
      end
      app.deadline.should be_nil
    end
  end

  it "asks for turns while content is on its way and ends it on close" do
    with_request("x" * 1_000_000) do |app, reader|
      isolated(app) { block_thread(200) }
      (app.deadline.not_nil! - Time.instant).should be <= 10.milliseconds
      app.close
      read_blocking(reader, 3.seconds).not_nil!.bytesize.should be < 1_000_000
    end
  end
end
