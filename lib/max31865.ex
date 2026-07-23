defmodule Max31865 do
  @moduledoc """
    Driver for the MAX31865 thermocouple amplifier for use on a Raspberry Pi.
  """

  @doc """
  Returns the calculated temperature of the connected RTD in degrees Celsius.

  Accepts a Server name when multiple MAX31865 modules are connected, but
  defaults to the module name if none is set. Returns `{:error, reason}` when
  the RTD read, SPI transfer, or one-shot cleanup fails.
  """
  defdelegate get_temp(server_name \\ Max31865.Server), to: Max31865.Server

  @doc """
  Returns the resistance of the connected RTD.

  Accepts a Server name when multiple MAX31865 modules are connected, but
  defaults to the module name if none is set. Returns `{:error, reason}` when
  the RTD read, SPI transfer, or one-shot cleanup fails.
  """
  defdelegate get_resistance(server_name \\ Max31865.Server), to: Max31865.Server

  @doc """
  Clears faults in the connected MAX31865 fault register.

  Accepts a Server name when multiple MAX31865 modules are connected, but
  defaults to the module name if none is set. Returns `:ok` or
  `{:error, reason}`.
  """
  defdelegate clear_faults(server_name \\ Max31865.Server), to: Max31865.Server
end
