require PolyHok
require Atiph

defmodule MtxLoader do
  def load!(path) do
    [_, "matrix", "coordinate", field, symmetry] =
      path
      |> File.stream!()
      |> Enum.take(1)
      |> hd()
      |> String.trim()
      |> String.split()

    unless field in ["real", "integer", "pattern"] do
      raise "unsupported matrix market field: #{field}"
    end

    unless symmetry in ["general", "symmetric", "hermitian", "skew-symmetric"] do
      raise "unsupported matrix market symmetry: #{symmetry}"
    end

    state =
      File.stream!(path)
      |> Stream.drop(1)
      |> Enum.reduce(
        %{dimensions: nil, buckets: nil},
        fn line, state ->
          line = String.trim(line)

          if line == "" or String.starts_with?(line, "%") do
            state
          else
            case state.dimensions do
              nil ->
                [rows, columns, _nnz] =
                  String.split(line) |> Enum.map(&String.to_integer/1)

                %{
                  dimensions: {rows, columns},
                  buckets: :array.new(rows, default: [])
                }

              {rows, columns} ->
                parts = String.split(line)

                {r, c, value} =
                  case {field, parts} do
                    {"pattern", [r, c]} ->
                      {String.to_integer(r) - 1,
                       String.to_integer(c) - 1, 1.0}

                    {_, [r, c, v]} ->
                      {String.to_integer(r) - 1,
                       String.to_integer(c) - 1,
                       parse_value(v)}

                    _ ->
                      raise "invalid Matrix Market entry: #{line}"
                  end

                if r < 0 or r >= rows or c < 0 or c >= columns do
                  raise "matrix coordinate out of bounds: #{line}"
                end

                buckets =
                  :array.set(
                    r,
                    [{c, value} | :array.get(r, state.buckets)],
                    state.buckets
                  )

                buckets =
                  if symmetry != "general" and r != c do
                    mirrored =
                      if symmetry == "skew-symmetric",
                        do: -value,
                        else: value

                    :array.set(
                      c,
                      [{r, mirrored} | :array.get(c, buckets)],
                      buckets
                    )
                  else
                    buckets
                  end

                %{state | buckets: buckets}
            end
          end
        end
      )

    {rows, columns} = state.dimensions

    {vals, cols, starts, ends, _count} =
      Enum.reduce(0..(rows - 1), {[], [], [], [], 0}, fn r,
                                                           {vs, cs, ss, es, n} ->
        entries = :array.get(r, state.buckets)
        count = length(entries)

        vs = Enum.reduce(entries, vs, fn {_c, v}, acc -> [v | acc] end)
        cs = Enum.reduce(entries, cs, fn {c, _v}, acc -> [c | acc] end)

        {vs, cs, [n | ss], [n + count | es], n + count}
      end)

    %{
      rows: rows,
      columns: columns,
      vals: Nx.tensor([0.0 | Enum.reverse(vals)], type: :f32),
      cols: Nx.tensor([0 | Enum.reverse(cols)], type: :s32),
      starts: Nx.tensor(Enum.reverse(starts), type: :s32),
      ends: Nx.tensor(Enum.reverse(ends), type: :s32)
    }
  end

  defp parse_value(value) do
    case Float.parse(value) do
      {number, ""} -> number
      _ -> raise "Invalid Matrix Market value: #{value}"
    end
  end
end


defmodule Main do
  def smvm() do
	vals   = Nx.tensor([0.0, 10.0, 2.0, 3.0, 4.0, 5.0, 1.0, 6.0], type: :f32) |> PolyHok.new_gnx
	cols   = Nx.tensor([0, 0, 3, 1, 1, 2, 0, 3], type: :s32) |> PolyHok.new_gnx
	starts = Nx.tensor([0, 2, 3, 5], type: :s32) |> PolyHok.new_gnx
	ends   = Nx.tensor([2, 3, 5, 7], type: :s32) |> PolyHok.new_gnx
	x      = Nx.tensor([1.0, 2.0, 3.0, 4.0], type: :f32) |> PolyHok.new_gnx

	p = Atiph.block do
	  scan(map(vals, cols, fn v, c -> v * gather(x, c) end), 0.0, fn acc, t -> acc + t end)
	end

	y = Atiph.block do
	  map(starts, ends, fn s, e -> gather(p, e) - gather(p, s) end)
	end
	IO.puts "y = #{inspect PolyHok.get_gnx(y)}"
  end

  def smvm_benchmark() do
    matrix = MtxLoader.load!("cop20k_A.mtx")
  
    vals = PolyHok.new_gnx(matrix.vals)
    cols = PolyHok.new_gnx(matrix.cols)
    starts = PolyHok.new_gnx(matrix.starts)
    ends = PolyHok.new_gnx(matrix.ends)
  
    x =
      Nx.broadcast(1.0, {matrix.columns})
      |> PolyHok.new_gnx
  
    run = fn ->
      p = Atiph.block do
        scan(
          map(vals, cols, fn v, c -> v * gather(x, c) end),
          0.0,
          fn acc, t -> acc + t end
        )
      end
  
      Atiph.block do
        map(starts, ends, fn s, e ->
          gather(p, e) - gather(p, s)
        end)
      end
    end
  
    run.()
  
    repetitions = 30
  
    {time, result} =
      :timer.tc(fn ->
        Enum.reduce(1..repetitions, nil, fn _, _ ->
          run.()
        end)
      end)
  
    output = PolyHok.get_gnx(result)
  
    IO.puts("Matrix: #{matrix.rows} x #{matrix.columns}")
    IO.puts("Nonzero entries: #{Nx.size(matrix.vals) - 1}")
    IO.puts("Average time: #{time / repetitions / 1000} ms")
    IO.puts("Output size: #{Nx.size(output)}")
  end

  def main() do
    n = 256 
    cpu_t1 = Nx.iota({n})
    cpu_t2 = Nx.iota({n})

    t1 = PolyHok.new_gnx(cpu_t1)
    t2 = PolyHok.new_gnx(cpu_t2)

    t1 |> IO.inspect
    t2 |> IO.inspect

    #Atiph.block do
    #  t1 |> map(t2, fn (x, y) -> x + y end)
    #end |> PolyHok.get_gnx |> IO.inspect

	smvm_benchmark()

    #Atiph.block do
    #  map(t1, t2, fn (x, y) -> x * y end) |> reduce(0, fn (x, y) -> x + y end)
    #end |> PolyHok.get_gnx |> IO.inspect

    #Atiph.block do
    #  map(t1, t2, fn (x, y) -> x * y end)
    #end |> PolyHok.get_gnx |> IO.inspect

    #Atiph.block do
    #  scan(t2, 0, fn (x, y) -> x + y end)
    #end |> PolyHok.get_gnx |> IO.inspect

    #Atiph.block do
    #  reduce(map(t1, fn x -> x * x * 0.001 end), 0, fn acc, v -> acc + v end)
    #end |> PolyHok.get_gnx |> IO.inspect

	#efen = PolyHok.phok fn x, i -> x[i] end
	#Atiph.block do
	#  map(all(t1), t2, fn a, b -> efen(a, b) end)
	#end |> PolyHok.get_gnx() |> IO.inspect

    #n = 32
    #ks = Nx.iota({n}, type: :f32) |> Nx.add(1) |> PolyHok.new_gnx
    #partial = Atiph.block do
    #  reduce(
	#	map(ks, fn k -> (4.0 * k * k) / (4.0 * k * k - 1.0) end),
	#	1.0,
	#	fn acc, t -> 1.0 * acc * t end
	#  )
    #end |> PolyHok.get_gnx()
	#partial |> IO.inspect
    ##pi_curve = Nx.multiply(partial, 2) |> IO.inspect

    #s = "(()(()))" <> ")("
    #cg = for(<<c <- s>>, do: c * 1.0) |> Nx.tensor(type: :f32) |> PolyHok.new_gnx
    #depth_g = Atiph.block do
    #  scan(map(cg, fn c -> 81.0 - 2.0 * c end), 0.0, fn acc, v -> acc + v end)
    #end
    #min_depth = Atiph.block do
    #  reduce(depth_g, 1.0e30, fn acc, d -> min(acc, d) end)
    #end |> PolyHok.get_gnx |> inspect |> then(fn x -> "depth: " <> x end) |> IO.puts
    #
    ##final = depth_g |> PolyHok.get_gnx |> Nx.to_number_at_end()

	#xs = Nx.iota({10}, type: :f32) |> PolyHok.new_gnx
    ## running maximum (APL's ⌈\)
    #Atiph.block do scan(xs, -1.0e30, fn acc, x -> max(acc, x) end) end |> PolyHok.get_gnx |> IO.inspect
    #
    ## global minimum
    #Atiph.block do reduce(xs, 1.0e30, fn acc, x -> min(acc, x) end) end |> PolyHok.get_gnx |> IO.inspect

  end
end

PolyHok.defmodule Testm1 do
  defk kname(a) do
    a[0] = min(1, 0)
  end
end
PolyHok.defmodule Testm2 do
  defk kname(a) do
    a[0] = min(2, 3)
  end
end
t = Nx.iota({1}) |> PolyHok.new_gnx
PolyHok.spawn(&Testm1.kname/1, {1, 1, 1}, {1, 1, 1}, [t])
t |> PolyHok.get_gnx |> IO.inspect

Main.main()

#q = Atiph.Macros.myquote do
#  require PolyHok
#  PolyHok.defmodule ModName do
#    defk k(a) do
#      a[1] = 5000
#    end
#  end
#end
#q |> IO.inspect
#
#Code.compile_quoted(q)
#
#t1 = PolyHok.new_gnx(Nx.tensor([1,2,3,4]))
#PolyHok.spawn(
#  &ModName.k/1,
#  {1, 1, 1},
#  {1, 1, 1},
#  [t1]
#)
