require "./mock_compositor"
require "../src/windowutil"

def with_app(globals = MockCompositor::CORE.merge(MockCompositor::SCALING), &)
  mock = MockCompositor.new(globals)
  app = WindowUtil::Window::App.new(WindowUtil::Wayland::Connection.from_socket(mock.client))
  begin
    yield app, mock
  ensure
    app.close
    mock.close
  end
end

# Runs *app* in its own fiber; the channel gets the error that ended it, or nil.
def run_app(app : WindowUtil::Window::App) : Channel(Exception?)
  done = Channel(Exception?).new(1)
  spawn do
    app.run
    done.send(nil)
  rescue error
    done.send(error)
  end
  done
end

def finish_app(done : Channel(Exception?)) : Nil
  select
  when error = done.receive
    raise error if error
  when timeout(5.seconds)
    raise "the app did not stop"
  end
end

def tile_surfaces(mock : MockCompositor) : Array(UInt32)
  mock.requests.select(&.name.==("wl_subcompositor.get_subsurface")).map(&.args[1])
end

# Returns whether each tile surface has a buffer after the requests so far.
def mapped_tiles(mock : MockCompositor) : Array(Bool)
  tile_surfaces(mock).map do |id|
    attach = mock.requests.reverse_each.find { |request| request.id == id && request.name == "wl_surface.attach" }
    !attach.nil? && attach.args[0] != 0
  end
end

def tile_positions(mock : MockCompositor) : Array({Int32, Int32})
  mock.requests.select(&.name.==("wl_subsurface.set_position")).map do |request|
    {request.args[0].unsafe_as(Int32), request.args[1].unsafe_as(Int32)}
  end
end
