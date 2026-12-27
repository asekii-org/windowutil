module WindowUtil
  class Window
    # :nodoc:
    # Asks the compositor to blur what lies behind one window.
    abstract class BackgroundBlur
      # Returns the blur of *surface* over the protocol the compositor offers.
      def self.create(app : App, surface : Wayland::Protocol::WlSurface) : BackgroundBlur?
        if manager = app.background_effects
          EffectBlur.new(app, manager, surface)
        elsif manager = app.kde_blur
          KdeBlur.new(app, manager, surface)
        end
      end

      @applied : Shape?

      def initialize(@app : App)
      end

      # Stages a blur below *shape*, or none for nil, for the next commit.
      def update(shape : Shape?) : Nil
        return if @applied == shape
        @applied = shape
        return apply(nil) unless shape
        region = @app.compositor.create_region(Wayland::NoopData.new)
        shape.each_rect { |rect| region.add(rect.x, rect.y, rect.width, rect.height) }
        apply(region)
        region.destroy
      end

      abstract def destroy : Nil

      private abstract def apply(region : Wayland::Protocol::WlRegion?) : Nil
    end

    # :nodoc:
    class EffectBlur < BackgroundBlur
      @effect : Wayland::Protocol::ExtBackgroundEffectSurfaceV1

      def initialize(app : App, manager : Wayland::Protocol::ExtBackgroundEffectManagerV1, surface : Wayland::Protocol::WlSurface)
        super(app)
        @effect = manager.get_background_effect(surface, Wayland::NoopData.new)
      end

      def destroy : Nil
        @effect.destroy
      end

      private def apply(region : Wayland::Protocol::WlRegion?) : Nil
        @effect.set_blur_region(region)
      end
    end

    # :nodoc:
    # Blurs through the older protocol of KDE.
    class KdeBlur < BackgroundBlur
      @effect : Wayland::Protocol::OrgKdeKwinBlur?

      def initialize(app : App, @manager : Wayland::Protocol::OrgKdeKwinBlurManager, @surface : Wayland::Protocol::WlSurface)
        super(app)
      end

      def destroy : Nil
        @effect.try(&.release)
        @effect = nil
      end

      # A surface commit picks up a new blur object, not a changed region, so
      # every change takes a new object.
      private def apply(region : Wayland::Protocol::WlRegion?) : Nil
        previous = @effect
        if region
          effect = @manager.create(@surface, Wayland::NoopData.new)
          effect.set_region(region)
          effect.commit
          @effect = effect
        else
          @manager.unset(@surface)
          @effect = nil
        end
        previous.try(&.release)
      end
    end
  end
end
