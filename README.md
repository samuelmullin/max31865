# Max31865

## Overview

Driver for the Max31865 thermocouple amplifier for use on a Raspberry Pi.  Tested with the Raspberry Pi Zero W V 1.2.  Should work similarly with other Raspberry PI devices.

For more detail on the Max31865 see the [datasheet](https://datasheets.maximintegrated.com/en/ds/MAX31865.pdf)

## Installation

Add to your deps

```elixir
defp deps do
    [
      ...
      {:max31865, "~> 0.1.0", hex: :max31865},
      ...
    ]
  end

```

## Usage

Start the server, passing in any required config. The example below allows one-shot conversions using Spidev0.1 on a Raspberry Pi with a three-wire PT100. For more information on configuration options, please see the [Server module](`Max31865.Server`).

```elixir
def application do
  [
    extra_applications: [:logger],
    mod: {MyApp.Application, []}
  ]
end

def start(_type, _args) do
  children = [
    {Max31865.Server, [rtd_wires: 3, spi_device_cs_pin: 1]}
  ]

  Supervisor.start_link(children, strategy: :one_for_one)
end
```

Then you can get the temperature of the probe. A conversion takes ~75ms to complete in one-shot mode. Successful values are returned in degrees Celsius; hardware, fault, and cleanup failures return `{:error, reason}`.

```elixir
iex(1)> Max31865.get_temp()
22.79218286783738
iex(2)> Max31865.get_resistance()
102.14
iex(3)> Max31865.get_temp()
{:error, :read_threshold_fault}
```

