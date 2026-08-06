defmodule Max31865.Conversions do
  @moduledoc """
  Contains logic for performing and obtaining the results of Conversions.
  """

  alias Max31865.Server
  alias Max31865.Registers.{ConfigRegister, FaultRegister, RTDResistanceRegister}

  @doc """
  Returns the current temperature of the RTD in degrees celcius.

  If auto_convert mode is enabled, this will be the result of the last conversion.  If it is disabled, a one-shot conversion will be performed and the result of that conversion will be returned.
  """
  def get_temp(%Server{} = server) do
    case get_resistance(server) do
      {:error, _reason} = error -> error
      resistance -> temperature_from_resistance(resistance, server.rtd_nominal)
    end
  end

  @doc """
  Returns the current resistance value for the RTD.

  If auto_convert mode is enabled, this will be the result of the last conversion.  If it is disabled, a one-shot conversion will be performed and the result of that conversion will be returned.
  """
  def get_resistance(%Server{} = server) do
    case get_raw_reading(server.auto_convert, server.max_ref) do
      {:ok, raw_reading} -> resistance_from_reading(raw_reading, server.ref_resistor)
      {:error, _reason} = error -> error
    end
  end

  defp get_raw_reading(_autoconvert = true, max_ref), do: auto_convert_reading(max_ref)
  defp get_raw_reading(_autoconvert = false, max_ref), do: one_shot_reading(max_ref)

  defp auto_convert_reading(max_ref) do
    RTDResistanceRegister.read(max_ref)
    |> check_fault_register(max_ref)
  end

  defp one_shot_reading(max_ref) do
    # Enable VBias and Clear Faults, then sleep for 10ms as we wait for the capacitors to charge
    case update_config(max_ref, fault_clear: 1, vbias: 1) do
      :ok ->
        Process.sleep(10)
        convert_once(max_ref)

      {:error, _reason} = error ->
        error
    end
  end

  defp convert_once(max_ref) do
    # Set the one shot mode bit. It will self clear after a conversion completes.
    case update_config(max_ref, one_shot: 1) do
      :ok ->
        # A cycle takes 52ms in 60Hz filter mode or 62.5ms in 50Hz filter mode to complete
        Process.sleep(65)

        RTDResistanceRegister.read(max_ref)
        |> check_fault_register(max_ref)
        |> finish_one_shot(max_ref)

      {:error, _reason} = error ->
        finish_one_shot(error, max_ref)
    end
  end

  # RTDResistanceRegister's own fault bit only catches readings outside the
  # (rarely-configured) Fault Threshold Register bounds. The chip's other
  # fault conditions — a disconnected/open RTD lead (ref_in_low, ref_in_high,
  # rtd_in_low) or a VBIAS voltage problem (over_under_voltage) — are latched
  # separately in the Fault Register and are otherwise silently ignored,
  # letting a lead-open condition produce a bogus-but-plausible temperature
  # instead of a clear error. Check it while VBIAS is still enabled, since
  # that's when these bits are populated.
  defp check_fault_register({:error, _reason} = error, _max_ref), do: error

  defp check_fault_register({:ok, _raw_reading} = ok, max_ref) do
    case FaultRegister.read(max_ref) do
      %FaultRegister{} = faults ->
        if sensor_fault?(faults), do: {:error, {:sensor_fault, faults}}, else: ok

      {:error, _reason} = error ->
        error
    end
  end

  defp sensor_fault?(%FaultRegister{} = faults) do
    faults.rtd_high_threshold == 1 or
      faults.rtd_low_threshold == 1 or
      faults.ref_in_low == 1 or
      faults.ref_in_high == 1 or
      faults.rtd_in_low == 1 or
      faults.over_under_voltage == 1
  end

  defp finish_one_shot(result, max_ref) do
    case disable_vbias(max_ref) do
      :ok ->
        result

      {:error, cleanup_reason} ->
        cleanup_failed(result, cleanup_reason)
    end
  end

  defp cleanup_failed({:ok, _raw_reading}, cleanup_reason) do
    {:error, {:cleanup_failed, cleanup_reason}}
  end

  defp cleanup_failed({:error, read_reason}, cleanup_reason) do
    {:error, {:read_failed_and_cleanup_failed, read_reason, cleanup_reason}}
  end

  defp disable_vbias(max_ref), do: update_config(max_ref, vbias: 0)

  defp update_config(max_ref, attrs) do
    case ConfigRegister.read(max_ref) do
      %ConfigRegister{} = config ->
        case ConfigRegister.write(struct(config, attrs), max_ref) do
          {:error, _reason} = error -> error
          _response -> :ok
        end

      {:error, _reason} = error ->
        error
    end
  end

  defp resistance_from_reading(reading, ref_resistor) do
    reading / 32768 * ref_resistor
  end

  defp temperature_from_resistance(resistance, rtd_nominal) do
    apply_primary_formula(resistance, rtd_nominal)
    |> apply_alternative_formula(resistance, rtd_nominal)
  end

  # Formula interpretation largely lifted from the adafruit implementation: https://github.com/adafruit/Adafruit_MAX31865/blob/master/Adafruit_MAX31865.cpp
  # If you want more detail check the datasheet: https://datasheets.maximintegrated.com/en/ds/MAX31865.pdf
  defp apply_primary_formula(resistance, rtd_nominal) do
    rtd_a = 3.9083e-3
    rtd_b = -5.775e-7

    z1 = -rtd_a
    z2 = rtd_a * rtd_a - 4 * rtd_b
    z3 = 4 * rtd_b / rtd_nominal
    z4 = 2 * rtd_b

    temp = z2 + z3 * resistance
    (:math.sqrt(temp) + z1) / z4
  end

  defp apply_alternative_formula(temp, _, _) when temp >= 0, do: temp

  defp apply_alternative_formula(_, resistance, rtd_nominal) do
    raw_reading = resistance / rtd_nominal * 100
    rpoly = raw_reading
    temp = -242.02 + 2.2228 * rpoly

    rpoly = rpoly * raw_reading
    temp = temp + 2.5859e-3 * rpoly

    rpoly = rpoly * raw_reading
    temp = temp - 4.8260e-6 * rpoly

    rpoly = rpoly * raw_reading
    temp = temp - 2.8183e-8 * rpoly

    rpoly = rpoly * raw_reading
    temp + 1.5243e-10 * rpoly
  end
end
