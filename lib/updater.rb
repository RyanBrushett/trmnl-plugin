require "error_payload"
require "payload"
require "weather"

class Updater
  HOURS_SHOWN = 8

  def initialize(weather:, events_source:, local_time:)
    @weather = weather
    @events_source = events_source
    @local_time = local_time
  end

  def body
    Payload.build(events: @events_source.call, weather: forecast, local_time: @local_time)
  rescue => error
    ErrorPayload.build(error, local_time: @local_time)
  end

  private

  # Weather can be a touch flakey: log it and carry on with the schedule rather than blanking the whole screen.
  def forecast
    @weather.next_hours(local_time: @local_time, hours: HOURS_SHOWN)
  rescue Weather::Error => error
    warn "weather unavailable: #{error.class}: #{error.message}"
    []
  end
end
