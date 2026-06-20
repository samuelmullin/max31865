defmodule Max31865.SPI do
  @moduledoc false

  def open(bus_name, opts \\ []) do
    spi_module().open(bus_name, opts)
  end

  def transfer(max_ref, data) do
    spi_module().transfer(max_ref, data)
  end

  defp spi_module do
    Application.get_env(:max31865, :spi_module, Circuits.SPI)
  end
end
