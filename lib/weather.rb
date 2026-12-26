require "json"
require "net/http"
require "openssl"
require "uri"

class Weather
  class Error < StandardError; end

  class RetryableError < Error; end
  private_constant :RetryableError

  ENDPOINT = URI("https://api.open-meteo.com/v1/forecast")
  HOURLY_VARIABLES = %w[temperature_2m weather_code precipitation_probability].freeze
  TIMEOUT_SECONDS = 10
  MAX_ATTEMPTS = 3
  RETRY_DELAY_SECONDS = 2
  SLEEPING_HOURS = (1..7)
  UNKNOWN_CONDITION = "unknown"
  NETWORK_ERRORS = [
    SocketError, SystemCallError, OpenSSL::SSL::SSLError, IOError,
    Net::ProtocolError, Net::HTTPBadResponse, Net::HTTPHeaderSyntaxError
  ].freeze
  # Grouped from Open-Meteo's WMO weather codes. The template draws one icon per name.
  CONDITIONS = {
    "clear" => [0],
    "partly" => [1, 2],
    "cloud" => [3],
    "fog" => [45, 48],
    "drizzle" => [51, 53, 55, 56, 57],
    "rain" => [61, 63, 65, 66, 67, 80, 81, 82],
    "snow" => [71, 73, 75, 77, 85, 86],
    "storm" => [95, 96, 97, 99]
  }.freeze

  #: (Integer, Integer, String, Integer) -> Weather::HourForecast
  HourForecast = Data.define(:hour_of_day, :temp_c, :condition, :pop_percent) do
    def to_a = [hour_of_day, temp_c, condition, pop_percent]
  end

  def initialize(lat:, lon:, retry_delay: RETRY_DELAY_SECONDS)
    @lat = lat
    @lon = lon
    @retry_delay = retry_delay
  end

  def next_hours(local_time:, hours:)
    forecast = get
    hourly = forecast.fetch("hourly")
    current_hour = local_hour_label(local_time, forecast.fetch("utc_offset_seconds"))

    labels = hourly.fetch("time")
    first = labels.index(current_hour)
    raise Error, "forecast does not include #{current_hour}" unless first

    waking = (first...labels.size).reject { |index| sleeping?(labels[index]) }
    raise Error, "forecast too short for #{hours} waking hours from #{current_hour}" if waking.size < hours

    waking.first(hours).map { |index| hour_forecast(hourly, index) }
  rescue KeyError => error
    raise Error, "Open-Meteo response is missing #{error.key.inspect}"
  end

  private

  def hour_of(label) = label[11, 2].to_i

  def sleeping?(label) = SLEEPING_HOURS.cover?(hour_of(label))

  def hour_forecast(hourly, index)
    label = hourly["time"][index]
    temperature, code, pop = HOURLY_VARIABLES.map do |variable|
      hourly.fetch(variable, [])[index] || raise(Error, "Open-Meteo has no #{variable} for #{label}")
    end

    HourForecast.new(hour_of_day: hour_of(label), temp_c: temperature.round, condition: condition_for(code), pop_percent: pop)
  end

  def condition_for(code)
    CONDITIONS.find { |_name, codes| codes.include?(code) }&.first || UNKNOWN_CONDITION
  end

  def local_hour_label(time, utc_offset_seconds)
    (time.getutc + utc_offset_seconds).strftime("%Y-%m-%dT%H:00")
  end

  # Open-Meteo has the odd short-lived 5xx or timeout. Retry those; anything
  # else (a 4xx, bad JSON) won't get better by asking again.
  def get
    attempt = 1
    begin
      fetch
    rescue RetryableError
      raise if attempt >= MAX_ATTEMPTS

      sleep(@retry_delay * attempt)
      attempt += 1
      retry
    end
  end

  def fetch
    uri = ENDPOINT.dup
    uri.query = URI.encode_www_form(
      latitude: @lat,
      longitude: @lon,
      hourly: HOURLY_VARIABLES.join(","),
      timezone: "auto",
      forecast_days: 2
    )

    response = Net::HTTP.start(
      uri.host, uri.port,
      use_ssl: true, open_timeout: TIMEOUT_SECONDS, read_timeout: TIMEOUT_SECONDS
    ) { |http| http.get(uri.request_uri) }
    unless response.is_a?(Net::HTTPSuccess)
      retryable = response.is_a?(Net::HTTPServerError) || response.is_a?(Net::HTTPTooManyRequests)
      raise retryable ? RetryableError : Error, "Open-Meteo returned HTTP #{response.code}"
    end

    JSON.parse(response.body)
  rescue Net::OpenTimeout, Net::ReadTimeout
    raise RetryableError, "Open-Meteo timed out after #{TIMEOUT_SECONDS} seconds"
  rescue *NETWORK_ERRORS => error
    raise RetryableError, "Open-Meteo unreachable (#{error.class})"
  rescue JSON::ParserError
    raise Error, "Open-Meteo returned something that is not JSON"
  end
end
