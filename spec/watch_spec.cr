require "./spec_helper"
require "./window_helper"

private alias Ready = WindowUtil::Window::Ready

private def with_pipe(&)
  reader, writer = IO.pipe
  reader.read_buffering = false
  writer.sync = true
  begin
    yield reader, writer
  ensure
    reader.close
    writer.close
  end
end

private def expect_within(channel : Channel(T)) : T forall T
  select
  when value = channel.receive
    value
  when timeout(5.seconds)
    raise "nothing happened in time"
  end
end

describe "WindowUtil::Window::App#watch" do
  it "calls the block when data arrives while the loop waits" do
    with_app do |app, _|
      with_pipe do |reader, writer|
        app.window
        got = Channel(Ready).new(8)
        app.watch(reader.fd) do |ready|
          reader.read(Bytes.new(16))
          got.send(ready)
        end
        done = run_app(app)
        2.times do
          sleep 20.milliseconds
          writer << "x"
          expect_within(got).should eq(Ready::Read)
        end
        app.stop
        finish_app(done)
      end
    end
  end

  it "calls the block again while data remains" do
    with_app do |app, _|
      with_pipe do |reader, writer|
        app.window
        text = ""
        writer << "abc"
        app.watch(reader.fd) do |_|
          byte = Bytes.new(1)
          reader.read(byte)
          text += String.new(byte)
          app.stop if text.size == 3
        end
        finish_app(run_app(app))
        text.should eq("abc")
      end
    end
  end

  it "reports room to write" do
    with_app do |app, _|
      with_pipe do |_, writer|
        app.window
        seen = Ready::None
        app.watch(writer.fd, Ready::Write) do |ready|
          seen = ready
          app.stop
        end
        finish_app(run_app(app))
        seen.should eq(Ready::Write)
      end
    end
  end

  it "reports a hangup" do
    with_app do |app, _|
      with_pipe do |reader, writer|
        app.window
        seen = Ready::None
        app.watch(reader.fd) do |ready|
          seen = ready
          app.unwatch(reader.fd)
          app.stop
        end
        done = run_app(app)
        sleep 20.milliseconds
        writer.close
        finish_app(done)
        seen.should eq(Ready::Hangup)
      end
    end
  end

  it "replaces the earlier watch of a descriptor" do
    with_app do |app, _|
      with_pipe do |reader, writer|
        app.window
        calls = [] of String
        app.watch(reader.fd) { |_| calls << "first" }
        app.watch(reader.fd) do |_|
          calls << "second"
          app.stop
        end
        writer << "x"
        finish_app(run_app(app))
        calls.should eq(["second"])
      end
    end
  end

  it "stops calling once unwatched inside a block" do
    with_app do |app, _|
      with_pipe do |reader, writer|
        with_pipe do |other, other_writer|
          app.window
          calls = 0
          both = [reader.fd, other.fd]
          both.each do |fd|
            app.watch(fd) do |_|
              calls += 1
              both.each { |each_fd| app.unwatch(each_fd) }
            end
          end
          writer << "x"
          other_writer << "x"
          done = run_app(app)
          sleep 50.milliseconds
          app.stop
          finish_app(done)
          calls.should eq(1)
          # The app never closes the caller's descriptor.
          reader.read(Bytes.new(1)).should eq(1)
        end
      end
    end
  end

  it "lets a block close the app" do
    with_app do |app, _|
      with_pipe do |reader, writer|
        app.window
        app.watch(reader.fd) { |_| app.close }
        writer << "x"
        finish_app(run_app(app))
        app.closed?.should be_true
      end
    end
  end

  it "runs other fibers while a watch stays ready" do
    with_app do |app, _|
      with_pipe do |reader, writer|
        app.window
        writer << "x"
        app.watch(reader.fd) { |_| }
        done = run_app(app)
        ticks = Channel(Nil).new
        spawn do
          3.times { sleep 1.millisecond }
          ticks.send(nil)
        end
        expect_within(ticks)
        app.stop
        finish_app(done)
      end
    end
  end

  it "refuses a bad descriptor and a missing direction" do
    with_app do |app, _|
      expect_raises(WindowUtil::Wayland::IOError) { app.watch(-1) { |_| } }
      with_pipe do |reader, _|
        expect_raises(ArgumentError) { app.watch(reader.fd, Ready::Hangup) { |_| } }
      end
    end
  end
end

describe "WindowUtil::Window::App#step" do
  it "waits up to the timeout" do
    with_app do |app, mock|
      app.window
      5.times { app.step(10.milliseconds).should be_true }
      mock.settle
      start = Time.instant
      5.times { app.step(20.milliseconds).should be_true }
      elapsed = Time.instant - start
      elapsed.should be >= 60.milliseconds
      elapsed.should be < 2.seconds
    end
  end

  it "does not wait with a zero timeout" do
    with_app do |app, _|
      app.window
      start = Time.instant
      50.times { app.step(Time::Span.zero).should be_true }
      (Time.instant - start).should be < 1.second
    end
  end

  it "handles events and watches" do
    with_app do |app, mock|
      with_pipe do |reader, writer|
        window = app.window
        called = false
        app.watch(reader.fd) do |_|
          called = true
          app.unwatch(reader.fd)
        end
        app.step(10.milliseconds)
        mock.wait("wl_surface.commit")
        mock.configure_toplevel(0, 0, 1_u32)
        writer << "x"
        100.times do
          break if called && window.configured?
          app.step(20.milliseconds)
        end
        called.should be_true
        window.configured?.should be_true
      end
    end
  end

  it "returns false once after a stop between two steps" do
    with_app do |app, _|
      app.window
      app.step(1.millisecond).should be_true
      app.stop
      app.step(1.millisecond).should be_false
      app.step(1.millisecond).should be_true
    end
  end

  it "returns false when a waiting step is stopped" do
    with_app do |app, _|
      app.window
      spawn do
        sleep 20.milliseconds
        app.stop
      end
      steps = 0
      while app.step(5.seconds)
        steps += 1
        raise "stop was lost" if steps > 100
      end
    end
  end

  it "returns false when the last window is closed" do
    with_app do |app, _|
      window = app.window
      app.step(1.millisecond).should be_true
      window.close
      app.step(1.millisecond).should be_false
    end
  end

  it "goes on without windows when idle is allowed" do
    with_app do |app, _|
      app.step(1.millisecond, idle: true).should be_true
      window = app.window
      app.step(1.millisecond, idle: true).should be_true
      window.close
      app.step(1.millisecond, idle: true).should be_true
      app.stop
      app.step(1.millisecond, idle: true).should be_false
    end
  end

  it "refuses to run inside itself" do
    with_app do |app, _|
      with_pipe do |reader, writer|
        app.window
        message = nil
        app.watch(reader.fd) do |_|
          app.unwatch(reader.fd)
          begin
            app.step
          rescue error : WindowUtil::Wayland::Error
            message = error.message
          end
        end
        writer << "x"
        20.times { break if message; app.step(10.milliseconds) }
        message.should eq("app is already running")
      end
    end
  end
end
