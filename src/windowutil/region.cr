module WindowUtil
  class Window
    # :nodoc:
    # Set of pixels kept as rectangles that never overlap, so translucent
    # drawing touches each pixel once.
    class Region
      # Added rectangles beyond this many are merged, trading area for count.
      LIMIT = 16

      def self.full(width : Int32, height : Int32) : Region
        region = new
        region.add(Rect.new(0, 0, width, height))
        region
      end

      def initialize
        @rects = [] of Rect
      end

      # Stays valid until the region changes.
      def rects : Slice(Rect)
        Slice.new(@rects.to_unsafe, @rects.size, read_only: true)
      end

      def empty? : Bool
        @rects.empty?
      end

      def clear : Nil
        @rects.clear
      end

      def add(rect : Rect) : Nil
        return if rect.empty? || @rects.any?(&.contains?(rect))
        @rects.reject! { |other| rect.contains?(other) }
        pieces = [rect]
        @rects.each { |other| pieces = Region.cut(pieces, other) }
        @rects.concat(pieces)
        while @rects.size > LIMIT
          merge_cheapest
        end
      end

      def add(region : Region) : Nil
        region.rects.each { |rect| add(rect) }
      end

      def subtract(region : Region) : Nil
        region.rects.each { |hole| @rects = Region.cut(@rects, hole) }
      end

      protected def self.cut(rects : Array(Rect), hole : Rect) : Array(Rect)
        return rects if rects.none? { |rect| !rect.intersect(hole).empty? }
        pieces = [] of Rect
        rects.each do |rect|
          shared = rect.intersect(hole)
          if shared.empty?
            pieces << rect
            next
          end
          {
            Rect.between(rect.x, rect.y, rect.right, shared.y),
            Rect.between(rect.x, shared.y, shared.x, shared.bottom),
            Rect.between(shared.right, shared.y, rect.right, shared.bottom),
            Rect.between(rect.x, shared.bottom, rect.right, rect.bottom),
          }.each { |piece| pieces << piece unless piece.empty? }
        end
        pieces
      end

      private def merge_cheapest : Nil
        box = @rects[0].union(@rects[1])
        least = Int64::MAX
        @rects.each_with_index do |first, index|
          (index + 1).upto(@rects.size - 1) do |other|
            second = @rects.unsafe_fetch(other)
            union = first.union(second)
            waste = union.area - first.area - second.area
            next if waste >= least
            least = waste
            box = union
          end
        end

        # The box may reach into further rectangles, which then join it.
        loop do
          count = @rects.size
          @rects.reject! do |rect|
            next false if rect.intersect(box).empty?
            box = box.union(rect)
            true
          end
          break if @rects.size == count
        end
        @rects << box
      end
    end
  end
end
