require "test_helper"
require "weather"

class WeatherTest < Minitest::Test
  URL = "https://api.open-meteo.com/v1/forecast"
  LONGYEARBYEN = {lat: 78.216667, lon: 15.633333}.freeze

  def setup
    stub_request(:get, URL).with(query: hash_including({})).to_return(
      status: 200,
      body: fixture("open_meteo.json"),
      headers: {"Content-Type" => "application/json"}
    )
    @weather = Weather.new(**LONGYEARBYEN, retry_delay: 0)
    @afternoon = Time.new(2026, 9, 29, 14, 30, 0, SVALBARD_OFFSET)
  end

  def test_starts_at_the_current_local_hour
    hours = @weather.next_hours(local_time: @afternoon, hours: 8).map(&:hour_of_day)

    assert_equal [14, 15, 16, 17, 18, 19, 20, 21], hours
  end

  def test_works_out_local_hour_from_a_time_in_any_zone
    same_moment_elsewhere = Time.new(2026, 9, 29, 5, 30, 0, "-07:00")
    hours = @weather.next_hours(local_time: same_moment_elsewhere, hours: 2).map(&:hour_of_day)

    assert_equal [14, 15], hours
  end

  def test_each_hour_is_sent_as_hour_temp_condition_and_pop_in_that_order
    wire_row = @weather.next_hours(local_time: @afternoon, hours: 1).first.to_a

    assert_equal [14, 2, "cloud", 20], wire_row
    assert_equal [Integer, Integer, String, Integer], wire_row.map(&:class)
  end

  def stub_weather_codes(codes, from_index: 14)
    forecast = JSON.parse(fixture("open_meteo.json"))
    codes.each_with_index { |code, offset| forecast["hourly"]["weather_code"][from_index + offset] = code }
    stub_request(:get, URL).with(query: hash_including({})).to_return(status: 200, body: forecast.to_json)
  end

  def test_groups_wmo_codes_into_conditions
    stub_weather_codes([0, 2, 3, 45, 53, 65, 73, 97])

    conditions = @weather.next_hours(local_time: @afternoon, hours: 8).map(&:condition)

    assert_equal %w[clear partly cloud fog drizzle rain snow storm], conditions
  end

  def test_every_documented_wmo_code_has_a_condition
    documented = [0, 1, 2, 3, 45, 48, 51, 53, 55, 56, 57, 61, 63, 65, 66, 67, 71, 73, 75, 77, 80, 81, 82, 85, 86, 95, 96, 97, 99]
    known = Weather::CONDITIONS.values.flatten

    assert_empty documented - known
  end

  def test_an_unrecognised_code_becomes_unknown
    stub_weather_codes([42])

    assert_equal "unknown", @weather.next_hours(local_time: @afternoon, hours: 1).first.condition
  end

  def hours_from(hour, minute = 0, count: 8, day: 29)
    local_time = Time.new(2026, 9, day, hour, minute, 0, SVALBARD_OFFSET)

    @weather.next_hours(local_time: local_time, hours: count).map(&:hour_of_day)
  end

  def test_includes_midnight
    assert_equal [17, 18, 19, 20, 21, 22, 23, 0], hours_from(17)
  end

  def test_skips_the_sleeping_hours_and_carries_on_into_the_next_morning
    assert_equal [21, 22, 23, 0, 8], hours_from(21, 30, count: 5)
  end

  def test_seven_is_still_sleeping
    assert_equal [8], hours_from(7, 59, count: 1)
  end

  def test_one_is_the_first_sleeping_hour
    assert_equal [0], hours_from(0, 59, count: 1)
    assert_equal [8], hours_from(1, count: 1)
  end

  def test_sends_coordinates_and_asks_for_the_hourly_variables
    @weather.next_hours(local_time: @afternoon, hours: 8)

    assert_requested :get, URL, query: hash_including(
      "latitude" => "78.216667",
      "longitude" => "15.633333",
      "hourly" => "temperature_2m,weather_code,precipitation_probability",
      "timezone" => "auto"
    )
  end

  def test_raises_a_clear_error_when_the_server_keeps_failing
    stub_request(:get, URL).with(query: hash_including({})).to_return(status: 503)

    error = assert_raises(Weather::Error) { @weather.next_hours(local_time: @afternoon, hours: 8) }

    assert_match(/503/, error.message)
    assert_requested :get, URL, query: hash_including({}), times: 3
  end

  def test_raises_a_clear_error_when_the_request_keeps_timing_out
    stub_request(:get, URL).with(query: hash_including({})).to_timeout

    error = assert_raises(Weather::Error) { @weather.next_hours(local_time: @afternoon, hours: 8) }

    assert_match(/timed out/, error.message)
    assert_requested :get, URL, query: hash_including({}), times: 3
  end

  def test_recovers_when_a_retry_succeeds
    stub_request(:get, URL).with(query: hash_including({}))
      .to_return({status: 503}, {status: 200, body: fixture("open_meteo.json")})

    hours = @weather.next_hours(local_time: @afternoon, hours: 2).map(&:hour_of_day)

    assert_equal [14, 15], hours
    assert_requested :get, URL, query: hash_including({}), times: 2
  end

  def test_retries_when_rate_limited
    stub_request(:get, URL).with(query: hash_including({}))
      .to_return({status: 429}, {status: 200, body: fixture("open_meteo.json")})

    assert_equal [14], @weather.next_hours(local_time: @afternoon, hours: 1).map(&:hour_of_day)
  end

  def test_retries_connection_failures_then_raises_a_weather_error
    stub_request(:get, URL).with(query: hash_including({})).to_raise(Errno::ECONNRESET)

    error = assert_raises(Weather::Error) { @weather.next_hours(local_time: @afternoon, hours: 8) }

    assert_match(/unreachable \(Errno::ECONNRESET\)/, error.message)
    assert_requested :get, URL, query: hash_including({}), times: 3
  end

  def test_raises_a_weather_error_when_the_body_is_not_json
    stub_request(:get, URL).with(query: hash_including({})).to_return(status: 200, body: "<html>oops</html>")

    error = assert_raises(Weather::Error) { @weather.next_hours(local_time: @afternoon, hours: 8) }

    assert_match(/not JSON/, error.message)
    assert_requested :get, URL, query: hash_including({}), times: 1
  end

  def test_raises_a_weather_error_when_the_forecast_has_no_hourly_data
    stub_request(:get, URL).with(query: hash_including({})).to_return(status: 200, body: {utc_offset_seconds: 0}.to_json)

    error = assert_raises(Weather::Error) { @weather.next_hours(local_time: @afternoon, hours: 8) }

    assert_match(/missing "hourly"/, error.message)
  end

  def test_does_not_retry_a_client_error
    stub_request(:get, URL).with(query: hash_including({})).to_return(status: 400)

    assert_raises(Weather::Error) { @weather.next_hours(local_time: @afternoon, hours: 8) }
    assert_requested :get, URL, query: hash_including({}), times: 1
  end

  def test_raises_naming_the_hour_when_a_value_is_null
    forecast = JSON.parse(fixture("open_meteo.json"))
    forecast["hourly"]["temperature_2m"][15] = nil
    stub_request(:get, URL).with(query: hash_including({})).to_return(status: 200, body: forecast.to_json)

    error = assert_raises(Weather::Error) { @weather.next_hours(local_time: @afternoon, hours: 8) }

    assert_equal "Open-Meteo has no temperature_2m for 2026-09-29T15:00", error.message
  end

  def test_raises_when_the_forecast_does_not_cover_the_window
    far_future = Time.new(2027, 1, 1, 0, 0, 0, "+01:00")

    assert_raises(Weather::Error) { @weather.next_hours(local_time: far_future, hours: 8) }
  end

  def test_raises_when_the_window_runs_past_the_end_of_the_forecast
    last_evening = Time.new(2026, 9, 30, 20, 0, 0, SVALBARD_OFFSET)

    assert_raises(Weather::Error) { @weather.next_hours(local_time: last_evening, hours: 8) }
  end
end
