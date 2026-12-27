lib LibC
  fun memfd_create(name : Char*, flags : UInt) : Int
end

module WindowUtil
  class Window
    # :nodoc:
    # One mapped wl_buffer. Each buffer has its own memory, so a resize never
    # touches memory the compositor still reads.
    class ShmBuffer
      MFD_CLOEXEC = 1_u32

      # Outlives the constructor, so the release callback never sees a partial buffer.
      private class Usage
        property? busy = false
      end

      getter proxy : Wayland::Protocol::WlBuffer
      getter width : Int32
      getter height : Int32

      # Pixels that differ from the frame submitted last.
      getter missed : Region

      def initialize(shm : Wayland::Protocol::WlShm, queue : Wayland::QueueHandle(App), @width : Int32, @height : Int32)
        stride = @width.to_i64 * 4
        bytes = stride * @height
        if @width < 1 || @height < 1 || bytes > Int32::MAX
          raise ArgumentError.new("unsupported buffer size #{@width}x#{@height}")
        end

        @missed = Region.full(@width, @height)
        @usage = usage = Usage.new
        @size = LibC::SizeT.new(bytes)
        fd = LibC.memfd_create("windowutil", MFD_CLOEXEC)
        raise Wayland::IOError.new(Errno.value) if fd < 0
        begin
          raise Wayland::IOError.new(Errno.value) if LibC.ftruncate(fd, bytes) != 0
          @memory = LibC.mmap(nil, @size, LibC::PROT_READ | LibC::PROT_WRITE, LibC::MAP_SHARED, fd, 0)
          raise Wayland::IOError.new(Errno.value) if @memory == LibC::MAP_FAILED
          pool = shm.create_pool(fd, bytes.to_i32, Wayland::NoopData.new)
          @proxy = pool.create_buffer(0, @width, @height, stride.to_i32, Wayland::Protocol::WlShm::Format::Argb8888, queue) do |_, _, event|
            usage.busy = false if event.is_a?(Wayland::Protocol::WlBuffer::Event::Release)
          end
          pool.destroy
        ensure
          LibC.close(fd)
        end
      end

      def busy? : Bool
        @usage.busy?
      end

      # Marks the buffer as read by the compositor until it is released.
      def submit : Wayland::Protocol::WlBuffer
        @usage.busy = true
        @proxy
      end

      def pixels : Slice(UInt32)
        Slice.new(@memory.as(UInt32*), @width * @height)
      end

      def same_size?(other : ShmBuffer) : Bool
        @width == other.width && @height == other.height
      end

      def copy(rects : Slice(Rect), from source : ShmBuffer) : Nil
        target = pixels
        origin = source.pixels
        rects.each do |rect|
          rect.y.upto(rect.bottom - 1) do |row|
            start = row * @width + rect.x
            origin[start, rect.width].copy_to(target[start, rect.width])
          end
        end
      end

      def destroy : Nil
        return if @memory.null?
        @proxy.destroy
        LibC.munmap(@memory, @size)
        @memory = Pointer(Void).null
      end
    end

    # :nodoc:
    # Hands out free buffers of the requested size and keeps their contents
    # current. Each frame goes through `acquire`, `prepare` and `submit`.
    class ShmBufferPool
      LIMIT = 3

      def initialize(@shm : Wayland::Protocol::WlShm, @queue : Wayland::QueueHandle(App))
        @buffers = [] of ShmBuffer
        @last = nil.as(ShmBuffer?)
      end

      # Returns nil while the compositor holds every buffer; a release event
      # wakes the loop, which then asks again.
      def acquire(width : Int32, height : Int32) : ShmBuffer?
        @buffers.reject! do |buffer|
          stale = !buffer.busy? && (buffer.width != width || buffer.height != height)
          if stale
            @last = nil if buffer.same?(@last)
            buffer.destroy
          end
          stale
        end
        if free = @buffers.find { |buffer| !buffer.busy? }
          return free
        end
        return if @buffers.count { |buffer| buffer.width == width && buffer.height == height } >= LIMIT
        buffer = ShmBuffer.new(@shm, @queue, width, height)
        @buffers << buffer
        buffer
      end

      # Brings everything outside *damage* up to date and returns what is left to
      # paint: *damage*, or the whole buffer if there is no frame to copy from.
      def prepare(buffer : ShmBuffer, damage : Region) : Region
        last = @last
        # Until submitted, the buffer holds an unfinished frame nobody may copy.
        @last = nil
        return Region.full(buffer.width, buffer.height) unless last && last.same_size?(buffer)
        unless last.same?(buffer)
          buffer.missed.subtract(damage)
          buffer.copy(buffer.missed.rects, from: last)
        end
        damage
      end

      # Marks *buffer* as the newest frame, which differs from the one before in *damage*.
      def submit(buffer : ShmBuffer, damage : Region) : Wayland::Protocol::WlBuffer
        @buffers.each { |other| other.missed.add(damage) if other.same_size?(buffer) }
        buffer.missed.clear
        @last = buffer
        buffer.submit
      end

      def destroy : Nil
        @last = nil
        @buffers.each(&.destroy)
        @buffers.clear
      end
    end
  end
end
