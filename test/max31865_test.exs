defmodule Max31865.FakeSPI do
  use Agent

  def start_link(_opts) do
    Agent.start_link(fn -> %{config: 0, rtd_reads: [], transfers: []} end, name: __MODULE__)
  end

  def reset(rtd_reads \\ []) do
    Agent.update(__MODULE__, fn _ -> %{config: 0, rtd_reads: rtd_reads, transfers: []} end)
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
    {{:ok, <<0x80, config>>}, %{state | config: config}}
  end

  defp handle_transfer(<<0x01, 0x00, 0x00>>, %{rtd_reads: [response | rest]} = state) do
    {response, %{state | rtd_reads: rest}}
  end

  defp handle_transfer(data, state) do
    {{:ok, data}, state}
  end
end

defmodule Max31865Test do
  use ExUnit.Case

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

  test "temperature returns read errors instead of calculating from them" do
    Max31865.FakeSPI.reset([{:error, :spi_closed}])
    name = start_server!()

    assert Max31865.get_temp(name) == {:error, :spi_closed}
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
  end

  defp start_server! do
    name = :"max31865_#{System.unique_integer([:positive])}"
    start_supervised!({Max31865.Server, name: name})
    name
  end

  defp assert_start_error(reason, config) do
    trapping_exits? = Process.flag(:trap_exit, true)

    try do
      assert {:error, {:error, ^reason}} = Max31865.Server.start_link(config)
    after
      Process.flag(:trap_exit, trapping_exits?)
    end
  end
end
