require "socket"
require "./spec_helper"

# Speaks the wire protocol on the far end of a socket pair, records every
# request by name, and lets a spec send events.
class MockCompositor
  # *pipe* is the descriptor argument, which has no word in *args*.
  record Request, name : String, id : UInt32, args : Array(UInt32), pipe : IO::FileDescriptor? = nil

  # Requests that carry a descriptor.
  CARRIERS = {"wl_shm.create_pool", "wl_data_offer.receive", "zwp_primary_selection_offer_v1.receive"}

  # Request names by opcode.
  REQUESTS = {
    "wl_display"                              => %w[sync get_registry],
    "wl_registry"                             => %w[bind],
    "wl_compositor"                           => %w[create_surface create_region],
    "wl_shm"                                  => %w[create_pool],
    "wl_shm_pool"                             => %w[create_buffer destroy resize],
    "wl_buffer"                               => %w[destroy],
    "wl_surface"                              => %w[destroy attach damage frame set_opaque_region set_input_region commit set_buffer_transform set_buffer_scale damage_buffer offset],
    "wp_viewporter"                           => %w[destroy get_viewport],
    "wp_viewport"                             => %w[destroy set_source set_destination],
    "wp_fractional_scale_manager_v1"          => %w[destroy get_fractional_scale],
    "wp_fractional_scale_v1"                  => %w[destroy],
    "xdg_wm_base"                             => %w[destroy create_positioner get_xdg_surface pong],
    "xdg_surface"                             => %w[destroy get_toplevel get_popup set_window_geometry ack_configure],
    "xdg_toplevel"                            => %w[destroy set_parent set_title set_app_id show_window_menu move resize set_max_size set_min_size set_maximized unset_maximized set_fullscreen unset_fullscreen set_minimized],
    "zxdg_decoration_manager_v1"              => %w[destroy get_toplevel_decoration],
    "zxdg_toplevel_decoration_v1"             => %w[destroy set_mode unset_mode],
    "wl_region"                               => %w[destroy add subtract],
    "wl_subcompositor"                        => %w[destroy get_subsurface],
    "wl_subsurface"                           => %w[destroy set_position place_above place_below set_sync set_desync],
    "ext_background_effect_manager_v1"        => %w[destroy get_background_effect],
    "ext_background_effect_surface_v1"        => %w[destroy set_blur_region],
    "org_kde_kwin_blur_manager"               => %w[create unset],
    "org_kde_kwin_blur"                       => %w[commit set_region release],
    "xdg_toplevel_icon_manager_v1"            => %w[destroy create_icon set_icon],
    "xdg_toplevel_icon_v1"                    => %w[destroy set_name add_buffer],
    "wl_seat"                                 => %w[get_pointer get_keyboard get_touch release],
    "wl_pointer"                              => %w[set_cursor release],
    "wl_keyboard"                             => %w[release],
    "wl_touch"                                => %w[release],
    "wp_cursor_shape_manager_v1"              => %w[destroy get_pointer get_tablet_tool_v2],
    "wp_cursor_shape_device_v1"               => %w[destroy set_shape],
    "xdg_positioner"                          => %w[destroy set_size set_anchor_rect set_anchor set_gravity set_constraint_adjustment set_offset set_reactive set_parent_size set_parent_configure],
    "xdg_popup"                               => %w[destroy grab reposition],
    "xdg_activation_v1"                       => %w[destroy get_activation_token activate],
    "xdg_activation_token_v1"                 => %w[set_serial set_app_id set_surface commit destroy],
    "xdg_wm_dialog_v1"                        => %w[destroy get_xdg_dialog],
    "xdg_dialog_v1"                           => %w[destroy set_modal unset_modal],
    "wl_output"                               => %w[release],
    "zxdg_output_manager_v1"                  => %w[destroy get_xdg_output],
    "zxdg_output_v1"                          => %w[destroy],
    "zwlr_layer_shell_v1"                     => %w[get_layer_surface destroy],
    "zwlr_layer_surface_v1"                   => %w[set_size set_anchor set_exclusive_zone set_margin set_keyboard_interactivity get_popup ack_configure destroy set_layer set_exclusive_edge],
    "ext_session_lock_manager_v1"             => %w[destroy lock],
    "ext_session_lock_v1"                     => %w[destroy get_lock_surface unlock_and_destroy],
    "ext_session_lock_surface_v1"             => %w[destroy ack_configure],
    "zwp_pointer_constraints_v1"              => %w[destroy lock_pointer confine_pointer],
    "zwp_locked_pointer_v1"                   => %w[destroy set_cursor_position_hint set_region],
    "zwp_confined_pointer_v1"                 => %w[destroy set_region],
    "zwp_pointer_gestures_v1"                 => %w[get_swipe_gesture get_pinch_gesture release get_hold_gesture],
    "zwp_pointer_gesture_swipe_v1"            => %w[destroy],
    "zwp_pointer_gesture_pinch_v1"            => %w[destroy],
    "zwp_pointer_gesture_hold_v1"             => %w[destroy],
    "zwp_relative_pointer_manager_v1"         => %w[destroy get_relative_pointer],
    "zwp_relative_pointer_v1"                 => %w[destroy],
    "zwp_tablet_manager_v2"                   => %w[get_tablet_seat destroy],
    "zwp_tablet_seat_v2"                      => %w[destroy],
    "zwp_tablet_tool_v2"                      => %w[set_cursor destroy],
    "zwp_tablet_v2"                           => %w[destroy],
    "zwp_tablet_pad_v2"                       => %w[set_feedback destroy],
    "zwp_tablet_pad_group_v2"                 => %w[destroy],
    "zwp_tablet_pad_ring_v2"                  => %w[set_feedback destroy],
    "zwp_tablet_pad_strip_v2"                 => %w[set_feedback destroy],
    "zwp_tablet_pad_dial_v2"                  => %w[set_feedback destroy],
    "zwp_text_input_manager_v3"               => %w[destroy get_text_input],
    "zwp_text_input_v3"                       => %w[destroy enable disable set_surrounding_text set_text_change_cause set_content_type set_cursor_rectangle commit],
    "wl_data_device_manager"                  => %w[create_data_source get_data_device release],
    "wl_data_device"                          => %w[start_drag set_selection release],
    "wl_data_source"                          => %w[offer destroy set_actions],
    "wl_data_offer"                           => %w[accept receive destroy finish set_actions],
    "zwp_primary_selection_device_manager_v1" => %w[create_source get_device destroy],
    "zwp_primary_selection_device_v1"         => %w[set_selection destroy],
    "zwp_primary_selection_source_v1"         => %w[offer destroy],
    "zwp_primary_selection_offer_v1"          => %w[receive destroy],
  }

  # Requests whose first argument is a new object, with its interface.
  CREATES = {
    "wl_display.sync"                                        => "wl_callback",
    "wl_display.get_registry"                                => "wl_registry",
    "wl_compositor.create_surface"                           => "wl_surface",
    "wl_shm.create_pool"                                     => "wl_shm_pool",
    "wl_shm_pool.create_buffer"                              => "wl_buffer",
    "wl_surface.frame"                                       => "wl_callback",
    "wp_viewporter.get_viewport"                             => "wp_viewport",
    "wp_fractional_scale_manager_v1.get_fractional_scale"    => "wp_fractional_scale_v1",
    "xdg_wm_base.get_xdg_surface"                            => "xdg_surface",
    "xdg_surface.get_toplevel"                               => "xdg_toplevel",
    "zxdg_decoration_manager_v1.get_toplevel_decoration"     => "zxdg_toplevel_decoration_v1",
    "wl_compositor.create_region"                            => "wl_region",
    "wl_subcompositor.get_subsurface"                        => "wl_subsurface",
    "ext_background_effect_manager_v1.get_background_effect" => "ext_background_effect_surface_v1",
    "org_kde_kwin_blur_manager.create"                       => "org_kde_kwin_blur",
    "xdg_toplevel_icon_manager_v1.create_icon"               => "xdg_toplevel_icon_v1",
    "wl_seat.get_pointer"                                    => "wl_pointer",
    "wl_seat.get_keyboard"                                   => "wl_keyboard",
    "wl_seat.get_touch"                                      => "wl_touch",
    "wp_cursor_shape_manager_v1.get_pointer"                 => "wp_cursor_shape_device_v1",
    "xdg_wm_base.create_positioner"                          => "xdg_positioner",
    "xdg_surface.get_popup"                                  => "xdg_popup",
    "xdg_activation_v1.get_activation_token"                 => "xdg_activation_token_v1",
    "xdg_wm_dialog_v1.get_xdg_dialog"                        => "xdg_dialog_v1",
    "zwlr_layer_shell_v1.get_layer_surface"                  => "zwlr_layer_surface_v1",
    "ext_session_lock_manager_v1.lock"                       => "ext_session_lock_v1",
    "zxdg_output_manager_v1.get_xdg_output"                  => "zxdg_output_v1",
    "ext_session_lock_v1.get_lock_surface"                   => "ext_session_lock_surface_v1",
    "zwp_pointer_constraints_v1.lock_pointer"                => "zwp_locked_pointer_v1",
    "zwp_pointer_constraints_v1.confine_pointer"             => "zwp_confined_pointer_v1",
    "zwp_pointer_gestures_v1.get_swipe_gesture"              => "zwp_pointer_gesture_swipe_v1",
    "zwp_pointer_gestures_v1.get_pinch_gesture"              => "zwp_pointer_gesture_pinch_v1",
    "zwp_pointer_gestures_v1.get_hold_gesture"               => "zwp_pointer_gesture_hold_v1",
    "zwp_relative_pointer_manager_v1.get_relative_pointer"   => "zwp_relative_pointer_v1",
    "zwp_tablet_manager_v2.get_tablet_seat"                  => "zwp_tablet_seat_v2",
    "wp_cursor_shape_manager_v1.get_tablet_tool_v2"          => "wp_cursor_shape_device_v1",
    "zwp_text_input_manager_v3.get_text_input"               => "zwp_text_input_v3",
    "wl_data_device_manager.create_data_source"              => "wl_data_source",
    "wl_data_device_manager.get_data_device"                 => "wl_data_device",
    "zwp_primary_selection_device_manager_v1.create_source"  => "zwp_primary_selection_source_v1",
    "zwp_primary_selection_device_manager_v1.get_device"     => "zwp_primary_selection_device_v1",
  }

  CORE = {
    "wl_compositor" => 6_u32,
    "wl_shm"        => 1_u32,
    "xdg_wm_base"   => 6_u32,
  }

  SCALING = {
    "wp_viewporter"                  => 1_u32,
    "wp_fractional_scale_manager_v1" => 1_u32,
  }

  EFFECTS = {
    "wl_subcompositor"                 => 1_u32,
    "ext_background_effect_manager_v1" => 1_u32,
  }

  INPUT = {"wl_seat" => 10_u32, "wp_cursor_shape_manager_v1" => 1_u32}

  getter requests = [] of Request
  getter client : UNIXSocket

  def initialize(globals : Hash(String, UInt32))
    @client, @server = UNIXSocket.pair
    @objects = {1_u32 => "wl_display"}
    @next_server_id = 0xff000000_u32
    @received = Deque(Int32).new
    # The first proxies are wl_registry@2 and the roundtrip wl_callback@3.
    globals.each_with_index(1) do |(interface, version), name|
      @server.write(WaylandSpec.registry_global(2_u32, name.to_u32, interface, version))
    end
    @server.write(WaylandSpec.event(3_u32, 0_u16, 0_u32))
    spawn { serve }
  end

  def names : Array(String)
    @requests.map(&.name)
  end

  # Waits until *count* requests called *name* have arrived; returns the last of them.
  def wait(name : String, count : Int32 = 1) : Request
    wait_until("#{count}x #{name}") { @requests.count { |request| request.name == name } >= count }
    @requests.select { |request| request.name == name }[count - 1]
  end

  def wait_until(what : String, &) : Nil
    deadline = Time.instant + 5.seconds
    until yield
      raise "timed out waiting for #{what}; got #{names}" if Time.instant > deadline
      sleep 1.millisecond
    end
  end

  # Lets everything already sent take effect.
  def settle : Nil
    sleep 30.milliseconds
  end

  # Returns the newest object of *interface*.
  def object(interface : String) : UInt32
    @objects.select { |_, name| name == interface }.keys.last
  end

  def send(id : UInt32, opcode : Int32, args : Array(UInt32) = [] of UInt32) : Nil
    @server.write(message(id, opcode, args))
  end

  # Creates an object on the compositor's side, announces it with an event of
  # *parent* and returns its id.
  def introduce(parent : UInt32, opcode : Int32, interface : String) : UInt32
    id = @next_server_id
    @next_server_id += 1
    @objects[id] = interface
    send(parent, opcode, [id])
    id
  end

  # Sends an event that carries *file* as its descriptor argument.
  def send_file(id : UInt32, opcode : Int32, args : Array(UInt32), file : IO::FileDescriptor) : Nil
    bytes = message(id, opcode, args)
    # One control message: length, SOL_SOCKET, SCM_RIGHTS, descriptor, padding.
    control = StaticArray[20_u64, 0_u64, 0_u64]
    header = control.to_slice.unsafe_slice_of(UInt8)
    IO::ByteFormat::SystemEndian.encode(1_i32, header[8, 4])
    IO::ByteFormat::SystemEndian.encode(1_i32, header[12, 4])
    IO::ByteFormat::SystemEndian.encode(file.fd, header[16, 4])
    vector = LibC::Iovec.new(iov_base: bytes.to_unsafe.as(Void*), iov_len: bytes.size)
    socket_message = LibC::Msghdr.new
    socket_message.msg_iov = pointerof(vector)
    socket_message.msg_iovlen = 1
    socket_message.msg_control = header.to_unsafe.as(Void*)
    socket_message.msg_controllen = header.size
    sent = LibC.sendmsg(@server.fd, pointerof(socket_message), 0)
    raise "sendmsg sent #{sent} of #{bytes.size} bytes" unless sent == bytes.size
  end

  # Announces a global after startup.
  def announce(name : UInt32, interface : String, version : UInt32) : Nil
    @server.write(WaylandSpec.registry_global(2_u32, name, interface, version))
  end

  def withdraw(name : UInt32) : Nil
    send(2_u32, 1, [name])
  end

  def configure_toplevel(width : Int32, height : Int32, serial : UInt32, states : Array(UInt32) = [] of UInt32) : Nil
    send(object("xdg_toplevel"), 0, [width.to_u32, height.to_u32, states.size.to_u32 * 4] + states)
    send(object("xdg_surface"), 0, [serial])
  end

  def close : Nil
    @server.close
  end

  private def message(id : UInt32, opcode : Int32, args : Array(UInt32)) : Bytes
    bytes = Bytes.new(8 + args.size * 4)
    WaylandSpec.put_u32(bytes, 0, id)
    WaylandSpec.put_u32(bytes, 4, (bytes.size.to_u32 << 16) | opcode)
    args.each_with_index { |arg, index| WaylandSpec.put_u32(bytes, 8 + index * 4, arg) }
    bytes
  end

  private def serve : Nil
    chunk = Bytes.new(65_536)
    buffered = Bytes.empty
    while (size = receive_chunk(chunk)) > 0
      buffered += chunk[0, size]
      while buffered.size >= 8 && buffered.size >= (length = (WaylandSpec.u32(buffered, 4) >> 16).to_i)
        opcode = (WaylandSpec.u32(buffered, 4) & 0xffff).to_i
        args = Array.new(length // 4 - 2) { |index| WaylandSpec.u32(buffered, 8 + index * 4) }
        receive(WaylandSpec.u32(buffered, 0), opcode, args)
        buffered += length
      end
    end
  rescue ::IO::Error
    # The client or the spec closed the socket.
  end

  # Reads what has arrived into *chunk* and keeps the descriptors that came with it.
  private def receive_chunk(chunk : Bytes) : Int32
    control = StaticArray(UInt64, 32).new(0_u64)
    vector = LibC::Iovec.new(iov_base: chunk.to_unsafe.as(Void*), iov_len: chunk.size)
    message = LibC::Msghdr.new
    message.msg_iov = pointerof(vector)
    message.msg_iovlen = 1
    message.msg_control = control.to_unsafe.as(Void*)
    loop do
      message.msg_controllen = sizeof(StaticArray(UInt64, 32))
      # MSG_DONTWAIT | MSG_CMSG_CLOEXEC
      size = LibC.recvmsg(@server.fd, pointerof(message), 0x40000040)
      if size >= 0
        keep_descriptors(control.to_slice.to_unsafe_bytes[0, message.msg_controllen.to_i])
        return size.to_i
      end
      raise ::IO::Error.from_errno("recvmsg") unless Errno.value.eagain?
      Crystal::EventLoop.current.wait_readable(@server)
    end
  end

  # Each control message is a 16-byte header, then descriptors, padded to 8 bytes.
  private def keep_descriptors(control : Bytes) : Nil
    while control.size >= 16
      length = IO::ByteFormat::SystemEndian.decode(UInt64, control).to_i
      break if length < 16
      control[16, length - 16].unsafe_slice_of(Int32).each { |fd| @received << fd }
      control += {(length + 7) & ~7, control.size}.min
    end
  end

  private def receive(id : UInt32, opcode : Int32, args : Array(UInt32)) : Nil
    interface = @objects[id]
    name = "#{interface}.#{REQUESTS[interface][opcode]}"
    if name == "wl_registry.bind"
      # name, interface string, version, new id
      size = args[1].to_i
      @objects[args.last] = bound_interface(args, size)
    elsif created = CREATES[name]?
      @objects.delete(args[0])
      @objects[args[0]] = created
    end
    if CARRIERS.includes?(name)
      pipe = IO::FileDescriptor.new(@received.shift)
      if name == "wl_shm.create_pool"
        pipe.close
        pipe = nil
      end
    end
    @requests << Request.new(name, id, args, pipe)
  end

  private def bound_interface(args : Array(UInt32), size : Int32) : String
    String.build do |io|
      (size - 1).times { |index| io << ((args[2 + index // 4] >> (8 * (index % 4))) & 0xff).to_u8!.unsafe_chr }
    end
  end
end
