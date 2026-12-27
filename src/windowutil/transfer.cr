module WindowUtil
  class Window
    private TEXT_TYPES = {"text/plain;charset=utf-8", "text/plain", "UTF8_STRING"}

    # A program's request for content added with `Payload#defer`. The program waits
    # until it is answered, so call `#reply` or `#fail` in the end.
    class ContentRequest
      # Returns the requested type.
      getter mime_type : String

      # :nodoc:
      def initialize(@transfers : Transfers, @pipe : ::IO::FileDescriptor, @mime_type : String)
        @answered = false
      end

      # Sends *content* and returns whether the request was still open.
      def reply(content : String | Bytes) : Bool
        answer(content.is_a?(String) ? content.to_slice : content.dup)
      end

      # Ends the request without content.
      def fail : Nil
        answer(nil)
      end

      private def answer(content : Bytes?) : Bool
        return false if @answered
        @answered = true
        @transfers.answer(@pipe, content)
      end
    end

    # Content to hand to other programs, in one or more formats.
    #
    # Formats are MIME types, best first. A block is only called when another
    # program asks for that format, on the fiber that runs the `App`:
    #
    # ```
    # payload = WindowUtil::Window::Payload.text("plain fallback")
    # payload.add("text/html", "<b>rich</b>")
    # payload.add("image/png") { File.read("drawing.png") }
    # ```
    class Payload
      # Returns a payload offering *text* under the usual plain text types.
      def self.text(text : String) : self
        payload = new
        TEXT_TYPES.each { |type| payload.add(type, text) }
        payload
      end

      def initialize
        @contents = {} of String => Bytes | Proc(Bytes) | Proc(ContentRequest, Nil)
      end

      # Adds *content* as *mime_type*, replacing what that type had.
      def add(mime_type : String, content : String | Bytes) : self
        @contents[mime_type] = content.is_a?(String) ? content.to_slice : content.dup
        self
      end

      # Adds *mime_type* with the block producing its content each time it is asked for.
      def add(mime_type : String, &content : -> String | Bytes) : self
        @contents[mime_type] = -> : Bytes do
          produced = content.call
          produced.is_a?(String) ? produced.to_slice : produced
        end
        self
      end

      # Adds a type whose content is supplied later, through the `ContentRequest`
      # given to the block each time a program asks for it.
      def defer(mime_type : String, &answer : ContentRequest ->) : self
        @contents[mime_type] = answer
        self
      end

      # Returns the offered types in the order they were added.
      def mime_types : Array(String)
        @contents.keys
      end

      def empty? : Bool
        @contents.empty?
      end

      # :nodoc:
      def content(mime_type : String) : Bytes?
        case content = @contents[mime_type]?
        when Bytes       then content
        when Proc(Bytes) then content.call
        end
      end

      # :nodoc:
      def deferred(mime_type : String) : Proc(ContentRequest, Nil)?
        @contents[mime_type]?.as?(Proc(ContentRequest, Nil))
      end
    end

    # Content another program, or this one, offers for reading.
    abstract class Offer
      # Returns the offered types in the order the other program prefers them.
      getter mime_types = [] of String

      # :nodoc:
      getter id : Wayland::ObjectId

      # :nodoc:
      def initialize(@app : App, @id : Wayland::ObjectId)
      end

      # Returns whether `#read_text` can work.
      def text? : Bool
        !text_type.nil?
      end

      # Asks for the content as *mime_type* and returns whether that type is available.
      #
      # The block gets the bytes later, on the fiber that runs the `App`, or
      # nil when the other program failed or stalled. It is not called once
      # the app has closed.
      def read(mime_type : String, &done : Bytes? ->) : Bool
        return false unless live? && @mime_types.includes?(mime_type)
        @app.transfers.read(done) { |pipe| receive(mime_type, pipe) }
        true
      end

      # Asks for the content as text and returns whether there is any.
      #
      # The block gets valid UTF-8, or nil on failure; see `#read`.
      def read_text(&done : String? ->) : Bool
        return false unless type = text_type
        read(type) { |bytes| done.call(bytes.try { |text| String.new(text).scrub }) }
      end

      # :nodoc:
      abstract def destroy : Nil

      private abstract def live? : Bool
      private abstract def receive(mime_type : String, pipe : ::IO::FileDescriptor) : Nil

      # :nodoc:
      def text_type : String?
        TEXT_TYPES.find { |type| @mime_types.includes?(type) }
      end
    end

    # :nodoc:
    # Moves content through pipes, a piece per turn of the loop.
    #
    # The loop must never wait for a pipe: the program at the other end may be
    # this one, and would then wait for the loop. No fibers either: one spawned
    # by an app with a thread of its own runs in the default execution context,
    # where any blocking call holds it up.
    class Transfers
      # Longest silence of the other program before a transfer is given up.
      property timeout : Time::Span = 10.seconds

      def initialize(@app : App)
        @transfers = [] of Transfer
        @closed = false
      end

      # Yields the end to give away, then calls *done* with all that was written to it.
      def read(done : Bytes? ->, & : ::IO::FileDescriptor ->) : Nil
        return if @closed
        # O_NONBLOCK travels with the descriptor, and many programs lose data
        # when the end they were given does not block.
        reader, writer = ::IO.pipe(read_blocking: false, write_blocking: true)
        begin
          yield writer
        rescue error
          reader.close
          raise error
        ensure
          # The reader only sees the end once every copy of the writer is closed.
          writer.close
        end
        start(Incoming.new(reader, done), Ready::Read)
      end

      # Writes what *payload* has for *mime_type* to *pipe* and closes it.
      def write(pipe : ::IO::FileDescriptor, payload : Payload, mime_type : String) : Nil
        if !@closed && (answer = payload.deferred(mime_type))
          @transfers << Outgoing.new(pipe)
          answer.call(ContentRequest.new(self, pipe, mime_type))
          return
        end
        content = nil
        begin
          content = payload.content(mime_type) unless @closed
        ensure
          pipe.close unless content
        end
        # The block producing the content may have closed the app.
        return pipe.close if @closed
        send(Outgoing.new(pipe), content) if content
      end

      # Writes *content* to a pipe that waits for it, or gives up on it for nil.
      def answer(pipe : ::IO::FileDescriptor, content : Bytes?) : Bool
        return false unless transfer = @transfers.find(&.pipe.same?(pipe))
        @transfers.delete(transfer)
        if content && transfer.is_a?(Outgoing)
          send(transfer, content)
        else
          pipe.close
        end
        true
      end

      # Returns when the next silent transfer is given up.
      def deadline : Time::Instant?
        @transfers.compact_map(&.deadline).min?
      end

      # Gives up the transfers that were silent for too long.
      def expire : Nil
        return if @transfers.empty?
        now = App.now
        @transfers.dup.each do |transfer|
          next unless (deadline = transfer.deadline) && deadline <= now
          finish(transfer, complete: false)
        end
      end

      # Ends every transfer; their callbacks are not called any more.
      def close : Nil
        @closed = true
        @transfers.dup.each { |transfer| release(transfer) }
      end

      private def send(transfer : Outgoing, content : Bytes) : Nil
        ::IO::FileDescriptor.set_blocking(transfer.pipe.fd, false)
        transfer.content = content
        case transfer.advance
        in .pending?        then start(transfer, Ready::Write)
        in .done?, .failed? then transfer.pipe.close
        end
      end

      private def start(transfer : Transfer, ready : Ready) : Nil
        transfer.deadline = App.now + @timeout
        @transfers << transfer
        @app.watch(transfer.pipe.fd, ready) { advance(transfer) }
      rescue error
        release(transfer)
        raise error
      end

      private def advance(transfer : Transfer) : Nil
        case transfer.advance
        in .pending? then transfer.deadline = App.now + @timeout
        in .done?    then finish(transfer, complete: true)
        in .failed?  then finish(transfer, complete: false)
        end
      end

      private def finish(transfer : Transfer, *, complete : Bool) : Nil
        # An earlier callback of the same turn may have closed the app.
        return unless release(transfer)
        transfer.finish(complete) if transfer.is_a?(Incoming)
      end

      private def release(transfer : Transfer) : Bool
        return false unless @transfers.delete(transfer)
        # The watch holds a copy of the pipe, which would keep it open.
        @app.unwatch(transfer.pipe.fd)
        transfer.pipe.close
        true
      end
    end

    # :nodoc:
    # One pipe and what moves through it.
    abstract class Transfer
      enum Progress
        Pending
        Done
        Failed
      end

      private CHUNK = 65536
      # Pieces moved per turn, so that a fast program cannot hold up the loop.
      private CHUNKS = 16

      getter pipe : ::IO::FileDescriptor

      # Nil while the content is still to be supplied.
      property deadline : Time::Instant?

      def initialize(@pipe : ::IO::FileDescriptor)
      end

      # Moves what is possible without waiting.
      def advance : Progress
        CHUNKS.times do
          moved = move
          if moved < 0
            case Errno.value
            when .eintr?  then next
            when .eagain? then return Progress::Pending
            else               return Progress::Failed
            end
          end
          return Progress::Done if ended?(moved)
        end
        Progress::Pending
      end

      private abstract def move : Int64
      private abstract def ended?(moved : Int64) : Bool
    end

    # :nodoc:
    class Incoming < Transfer
      def initialize(pipe : ::IO::FileDescriptor, @done : Bytes? ->)
        super(pipe)
        @content = ::IO::Memory.new
        @chunk = Bytes.new(CHUNK)
      end

      def finish(complete : Bool) : Nil
        @done.call(complete ? @content.to_slice : nil)
      end

      private def move : Int64
        size = LibC.read(@pipe.fd, @chunk, @chunk.size).to_i64
        @content.write(@chunk[0, size]) if size > 0
        size
      end

      private def ended?(moved : Int64) : Bool
        moved == 0
      end
    end

    # :nodoc:
    class Outgoing < Transfer
      property content = Bytes.empty

      private def move : Int64
        size = LibC.write(@pipe.fd, @content, Math.min(@content.size, CHUNK)).to_i64
        @content += size if size > 0
        size
      end

      private def ended?(moved : Int64) : Bool
        @content.empty?
      end
    end
  end
end
