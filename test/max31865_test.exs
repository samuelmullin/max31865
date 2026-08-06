defmodule Max31865.FakeSPI do
  use Agent

  def start_link(_opts) do
    Agent.start_link(fn -> initial_state() end, name: __MODULE__)
  end

  def reset(opts_or_rtd_reads \\ []) do
    opts =
      if reset_opts?(opts_or_rtd_reads) do
        opts_or_rtd_reads
      else
        [rtd_reads: opts_or_rtd_reads]
      end

    Agent.update(__MODULE__, fn _ ->
      initial_state()
      |> Map.merge(%{
        config: Keyword.get(opts, :config, 0),
        rtd_reads: Keyword.get(opts, :rtd_reads, []),
        threshold_high: Keyword.get(opts, :threshold_high, 0),
        threshold_low: Keyword.get(opts, :threshold_low, 0),
        write_responses: Keyword.get(opts, :write_responses, []),
        fault_register: Keyword.get(opts, :fault_register, 0)
      })
    end)
  end

  def transfers do
    Agent.get(__MODULE__, &Enum.reverse(&1.transfers))
  end

  def config do
    Agent.get(__MODULE__, & &1.config)
  end

  def open(_bus_name, _opts), do: {:ok, __MODULE__}

  def transfer(_ref, data) do
    Agent.get_and_update(__MODULE__, fn state ->
      state = %{state | transfers: [data | state.transfers]}
      handle_transfer(data, state)
    end)
  end

  defp handle_transfer(<<0x00, 0x00>>, state) do
    {{:ok, <<0x00, state.config>>}, state}
  end

  defp handle_transfer(<<0x80, config>>, state) do
    handle_write_response(<<0x80, config>>, %{state | config: config})
  end

  defp handle_transfer(<<0x03, 0x00, 0x00>>, state) do
    {{:ok, <<0x00, state.threshold_high::16>>}, state}
  end

  defp handle_transfer(<<0x05, 0x00, 0x00>>, state) do
    {{:ok, <<0x00, state.threshold_low::16>>}, state}
  end

  defp handle_transfer(<<register, _::binary>> = data, state) when register in [0x83, 0x85] do
    handle_write_response(data, state)
  end

  defp handle_transfer(<<0x01, 0x00, 0x00>>, %{rtd_reads: [response | rest]} = state) do
    {response, %{state | rtd_reads: rest}}
  end

  defp handle_transfer(<<0x07, 0x00>>, state) do
    {{:ok, <<0x00, state.fault_register>>}, state}
  end

  defp handle_transfer(data, state) do
    {{:ok, data}, state}
  end

  defp handle_write_response(data, %{write_responses: [response | rest]} = state) do
    state = %{state | write_responses: rest}

    case response do
      :ok -> {{:ok, data}, state}
      {:error, _reason} = error -> {error, state}
    end
  end

  defp handle_write_response(data, state) do
    {{:ok, data}, state}
  end

  defp reset_opts?(opts) do
    Keyword.keyword?(opts) and
      Enum.any?(opts, fn {key, _value} ->
        key in [:config, :rtd_reads, :threshold_high, :threshold_low, :write_responses, :fault_register]
      end)
  end

  defp initial_state do
    %{
      config: 0,
      rtd_reads: [],
      threshold_high: 0,
      threshold_low: 0,
      transfers: [],
      write_responses: [],
      fault_register: 0
    }
  end
end

defmodule Max31865Test do
  use ExUnit.Case

  alias Max31865.Registers.FaultThresholdRegister

  setup do
    start_supervised!(Max31865.FakeSPI)
    Application.put_env(:max31865, :spi_module, Max31865.FakeSPI)

    on_exit(fn ->
      Application.delete_env(:max31865, :spi_module)
    end)

    :ok
  end

  test "clear_faults clears faults through the public API" do
    Max31865.FakeSPI.reset()
    name = start_server!()

    assert Max31865.clear_faults(name) == :ok

    assert <<0x80, _::4, _fault_cycle::2, 1::1, _filter::1>> =
             List.last(Max31865.FakeSPI.transfers())
  end

  test "get_resistance returns threshold faults instead of crashing" do
    Max31865.FakeSPI.reset([{:ok, <<0x00, 0x00, 0x01>>}])
    name = start_server!()

    assert Max31865.get_resistance(name) == {:error, :read_threshold_fault}
  end

  test "one-shot reads disable vbias even when the RTD read fails" do
    Max31865.FakeSPI.reset([{:error, :spi_closed}])
    name = start_server!()

    assert Max31865.get_resistance(name) == {:error, :spi_closed}
    assert <<_::1, _::7>> = <<Max31865.FakeSPI.config()>>
    assert Max31865.FakeSPI.config() < 128
  end

  test "one-shot reads return cleanup errors when disabling vbias fails" do
    Max31865.FakeSPI.reset(
      rtd_reads: [{:ok, <<0x00, 0x40, 0x00>>}],
      write_responses: [:ok, :ok, :ok, {:error, :disable_failed}]
    )

    name = start_server!()

    assert Max31865.get_resistance(name) == {:error, {:cleanup_failed, :disable_failed}}
  end

  test "temperature returns read errors instead of calculating from them" do
    Max31865.FakeSPI.reset([{:error, :spi_closed}])
    name = start_server!()

    assert Max31865.get_temp(name) == {:error, :spi_closed}
  end

  test "get_resistance returns calculated resistance for successful one-shot reads" do
    Max31865.FakeSPI.reset([{:ok, <<0x00, 0x40, 0x00>>}])
    name = start_server!()

    assert Max31865.get_resistance(name) == 107.5
  end

  test "get_resistance surfaces a hardware-detected fault instead of returning a bogus reading" do
    # rtd_in_low set (bit 3) — the fault bit an open/disconnected RTD lead
    # trips. RTDResistanceRegister's own threshold-fault bit is unset, so
    # without checking the Fault Register this would silently succeed.
    Max31865.FakeSPI.reset(
      rtd_reads: [{:ok, <<0x00, 0x40, 0x00>>}],
      fault_register: 0x08
    )

    name = start_server!()

    assert Max31865.get_resistance(name) ==
             {:error,
              {:sensor_fault,
               %Max31865.Registers.FaultRegister{
                 rtd_high_threshold: 0,
                 rtd_low_threshold: 0,
                 ref_in_low: 0,
                 ref_in_high: 0,
                 rtd_in_low: 1,
                 over_under_voltage: 0
               }}}
  end

  test "a hardware-detected fault still disables vbias during cleanup" do
    Max31865.FakeSPI.reset(rtd_reads: [{:ok, <<0x00, 0x40, 0x00>>}], fault_register: 0x08)
    name = start_server!()

    Max31865.get_resistance(name)

    assert Max31865.FakeSPI.config() < 128
  end

  test "get_temp returns calculated temperature for successful reads" do
    Max31865.FakeSPI.reset([{:ok, <<0x00, 0x40, 0x00>>}])
    name = start_server!()

    assert_in_delta Max31865.get_temp(name), 19.24465, 0.00001
  end

  test "get_temp surfaces a hardware-detected fault instead of a bogus temperature" do
    Max31865.FakeSPI.reset(rtd_reads: [{:ok, <<0x00, 0x40, 0x00>>}], fault_register: 0x08)
    name = start_server!()

    assert {:error, {:sensor_fault, %Max31865.Registers.FaultRegister{rtd_in_low: 1}}} =
             Max31865.get_temp(name)
  end

  test "auto-convert reads also surface hardware-detected faults" do
    Max31865.FakeSPI.reset(rtd_reads: [{:ok, <<0x00, 0x40, 0x00>>}], fault_register: 0x08)
    name = start_server!(auto_convert: true)

    assert {:error, {:sensor_fault, %Max31865.Registers.FaultRegister{rtd_in_low: 1}}} =
             Max31865.get_resistance(name)
  end

  test "auto-convert reads current RTD value without starting one-shot conversion" do
    Max31865.FakeSPI.reset([{:ok, <<0x00, 0x40, 0x00>>}])
    name = start_server!(auto_convert: true)

    assert Max31865.get_resistance(name) == 107.5

    refute Enum.any?(Max31865.FakeSPI.transfers(), fn
             <<0x80, _::2, 1::1, _::5>> -> true
             _transfer -> false
           end)
  end

  test "start_link rejects unknown config keys" do
    assert_start_error(
      {:unknown_config_keys, [:unknown]},
      name: :unknown_config_test,
      unknown: true
    )
  end

  test "start_link rejects invalid config values" do
    assert_start_error(
      {:invalid_config, :rtd_wires, 5},
      name: :invalid_wires_test,
      rtd_wires: 5
    )

    assert_start_error(
      {:invalid_config, :filter_select_mode, 55},
      name: :invalid_filter_test,
      filter_select_mode: 55
    )

    assert_start_error(
      {:invalid_config, :rtd_nominal, 0},
      name: :invalid_nominal_test,
      rtd_nominal: 0
    )

    assert_start_error(
      {:invalid_config, :ref_resistor, -1.0},
      name: :invalid_ref_test,
      ref_resistor: -1.0
    )

    assert_start_error(
      {:invalid_config, :spi_device, -1},
      name: :invalid_spi_device_test,
      spi_device: -1
    )

    assert_start_error(
      {:invalid_config, :spi_device_cs_pin, -1},
      name: :invalid_spi_cs_test,
      spi_device_cs_pin: -1
    )
  end

  test "start_link returns flat startup errors" do
    assert_start_error(
      {:invalid_config, :rtd_wires, 5},
      name: :flat_error_test,
      rtd_wires: 5
    )
  end

  test "fault threshold registers round trip boundary values" do
    Max31865.FakeSPI.reset(threshold_high: 65_535, threshold_low: 0)

    assert FaultThresholdRegister.read(:high, Max31865.FakeSPI) == {:ok, 65_535}
    assert FaultThresholdRegister.read(:low, Max31865.FakeSPI) == {:ok, 0}
    assert FaultThresholdRegister.write(:high, 255, Max31865.FakeSPI) == {:ok, 255}
    assert FaultThresholdRegister.write(:low, 256, Max31865.FakeSPI) == {:ok, 256}

    assert <<0x83, 0x00, 0xFF>> in Max31865.FakeSPI.transfers()
    assert <<0x85, 0x01, 0x00>> in Max31865.FakeSPI.transfers()
  end

  defp start_server!(config \\ []) do
    name = :"max31865_#{System.unique_integer([:positive])}"
    start_supervised!({Max31865.Server, Keyword.put(config, :name, name)})
    name
  end

  defp assert_start_error(reason, config) do
    trapping_exits? = Process.flag(:trap_exit, true)

    try do
      assert {:error, ^reason} = Max31865.Server.start_link(config)
    after
      Process.flag(:trap_exit, trapping_exits?)
    end
  end
end
