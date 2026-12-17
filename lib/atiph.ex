defmodule Macros do
  defmacro myquote(do: x) do
    y = Macro.prewalk(x, fn x ->
                           case x do
                             {:unq, _l, [s]} -> s
                             {f, _l, a} -> {:{}, [], [f, [], a]}
                             otherwise -> otherwise
                           end
                         end)
    y
  end
end

defmodule Atiph do
  require Macros

  def preprocess({:|>, _, [arg, {f, metadata, args}]}) do
    preprocess({f, metadata, [arg | args]})
  end

  def preprocess({:|>, _, [arg, f]}) do
    preprocess({f, [], [arg]})
  end

  def preprocess({:fn, _, [{:->, _, [names, body]}]}) do
    names = Enum.map(names, fn {x, _, nil} -> x end)
    {:function, names, preprocess(body)}
  end

  def preprocess({:gather, _, [src, idx]}) do
	{:gather, preprocess(src), preprocess(idx)}
  end

  def preprocess({vname, _, nil}) do
    true = is_atom(vname)
    {:var, vname}
  end

  def preprocess({:phok, _, args}) do
    {:polyhok_function, args}
  end

  def preprocess({op, _, args}) when op in [:min, :max] and is_list(args) do
    {:call, op, Enum.map(args, &preprocess/1)}
  end

  def preprocess({:map, _, args}) do
    [func | map_args] = Enum.reverse(args)
    map_args = Enum.reverse(map_args)
    map_args = Enum.map(map_args, &preprocess/1)
    func = preprocess(func)
    {:map, map_args, func}
  end

  def preprocess({:all, _, [arg]}) do
	{:all, preprocess(arg)}
  end

  def preprocess({:scan, _, args}) do
	[arg, init, func] = args
	arg = preprocess(arg)
	init = preprocess(init)
	func = preprocess(func)
	{:scan, arg, init, func}
  end

  def preprocess({:reduce, _, args}) do
    [arg, acc, func] = args
    arg = preprocess(arg)
    acc = preprocess(acc)
    func = preprocess(func)
    {:reduce, arg, acc, func}
  end

  def preprocess({f, _, args}) do
    true = is_list(args)
    f = preprocess(f)
    args = Enum.map(args, &preprocess/1)
    {:call, f, args}
  end

  def preprocess(x) when is_atom(x) do
    case x do
      :+ -> :+
      :- -> :-
      :* -> :*
      :/ -> :/
      x -> {:var, x}
    end
  end

  def preprocess(x) when is_number x do x end # @todo test this

  def get_free_vars(expr, bound_variables) do
    case expr do
      {:call, {:var, f}, args} ->
        [{:function, f}] ++
        Enum.flat_map(args, fn x -> get_free_vars(x, bound_variables) end)

      {:call, func, args} ->
        get_free_vars(func, bound_variables) ++
        Enum.flat_map(args, fn x -> get_free_vars(x, bound_variables) end)

      {:map, args, func} ->
        Enum.flat_map(args, fn x -> get_free_vars(x, bound_variables) end) ++
        get_free_vars(func, bound_variables)

      {:scan, arg, init, func} ->
        get_free_vars(arg, bound_variables) ++
        get_free_vars(init, bound_variables) ++
        get_free_vars(func, bound_variables)

      {:reduce, arg, acc, func} ->
        get_free_vars(arg, bound_variables) ++
        get_free_vars(acc, bound_variables) ++
        get_free_vars(func, bound_variables)

	  {:gather, src, idx} ->
		get_free_vars(src, bound_variables) ++ get_free_vars(idx, bound_variables)

      {:var, x} ->
        if Enum.any?(bound_variables, fn y -> y == x end) do [] else [{:var, x}] end

      {:all, x} -> get_free_vars(x, bound_variables)

      {:function, args, body} ->
        get_free_vars(body, bound_variables ++ args)

      x when is_atom(x) -> []
      x when is_number(x) -> []

    end |> Enum.uniq
  end

  def expand_funcall(ctx, func, args_quoted) do
    case func do
      :+ -> Enum.reduce(args_quoted, fn x, acc -> {:+, [], [acc, x]} end)
      :- ->
        case args_quoted do
          [x] -> {:-, [], [x]} # woah unary minus
          _ -> Enum.reduce(args_quoted, fn x, acc -> {:-, [], [acc, x]} end)
        end
      :* -> Enum.reduce(args_quoted, fn x, acc -> {:*, [], [acc, x]} end)
      :/ -> Enum.reduce(args_quoted, fn x, acc -> {:/, [], [acc, x]} end)
      op when op in [:min, :max] ->
        Enum.reduce(args_quoted, fn x, acc -> {op, [], [acc, x]} end)
      {:var, f} -> {f, [], args_quoted}
      {:function, args, body} ->
        true = length(args) == length(args_quoted)
        new_vars = Enum.zip_with([args, args_quoted], fn [a, b] -> {a, b, :scalar} end)
        {gamma} = ctx
        new_ctx = {new_vars ++ gamma}
        expand_inner(new_ctx, body)
    end
  end

  def expand_inner(ctx, expr) do
    case expr do
      {:call, f, args} ->
        args_q = Enum.map(args, fn x -> expand_inner(ctx, x) end)
        expand_funcall(ctx, f, args_q)
	  {:gather, {:var, x}, idx} ->
		{gamma} = ctx
		{_, value, _type} = Enum.find(gamma, fn {y, _, _} -> x == y end)
		src = if value == :free_var, do: {x, [], nil}, else: value
		{{:., [from_brackets: true], [Access, :get]}, [from_brackets: true], [src, expand_inner(ctx, idx)]}
      {:var, x} ->
        {gamma} = ctx
        {_, value, type} = Enum.find(gamma, fn {y, _, _} -> x == y end)
        out = if value == :free_var do
          {x, [], nil}
        else
          value
        end

        case type do
          :array -> {{:., [from_brackets: true], [Access, :get]}, [from_brackets: true], [out, {:index, [], nil}]}
          :scalar -> out
        end
      {:all, {:var, x}} ->
        {gamma} = ctx
        {_, value, type} = Enum.find(gamma, fn {y, _, _} -> x == y end)
        out = if value == :free_var do
          {x, [], nil}
        else
          value
        end
        out
      {:map, args, f} ->
        args_q = Enum.map(args, fn x -> expand_inner(ctx, x) end)
        expand_funcall(ctx, f, args_q)
	  x when is_number(x) -> x
      _ -> raise "todo #{inspect expr}"
    end
  end

  #def optimizelist(lst) do Enum.map(lst, &optimize/1) end

  #def optimize(blk) do
  #	case blk do
  #	  {:map, [{:map, args, func_f}], func_g} ->
  #		optimize({:map, optimizelist(args), {:compose, func_g, func_f}})
  #	  {:reduce, {:map, [arg], func_f}, init, func_g} ->
  #		{:reduce, [arg], {:compose, func_
  #	end
  #end
  def define_kernel(seed, base_name, arg_names, kblock) do
    h = :erlang.phash2({seed, base_name})
    mmod = String.to_atom("GeneratedModuleName_#{h}")
    kname = String.to_atom("GeneratedKernelName_#{base_name}_#{h}")
    mmod_quote = {:__aliases__, [alias: false], [mmod]}
    kheader = {kname, [], Enum.map(arg_names, fn x -> {x, [], nil} end)}
	mmod_quote = {:__aliases__, [alias: false], [mmod]}
	kheader = {kname, [], Enum.map(arg_names, fn x -> {x, [], nil} end)}
	q = Macros.myquote do
	  require PolyHok
	  PolyHok.defmodule unq(mmod_quote) do
		defk unq(kheader) do
		  unq(kblock)
		end
	  end
	end
	#q |> Macro.to_string |> IO.puts
	Code.eval_quoted(q)
	Function.capture(mmod, kname, length(arg_names))
  end

  def scan_combine_q(ctx, func) do
	expand_funcall(
      ctx,
      func,
      [Macros.myquote do sdata[tid - offset] end, Macros.myquote do sdata[tid] end]
	)
  end

  def scan_block_kblock(init_q, load_q, combine_q) do
	Macros.myquote do
      __shared__ sdata[256]
      tid = threadIdx.x
      i = blockIdx.x * blockDim.x + tid
      index = 0

	  val = 0.0
      val = unq(init_q)
      if i < arr_len do
		index = i
		val = unq(load_q)
      end
      sdata[tid] = 0.0
      sdata[tid] = val
      __syncthreads()

      offset = 1
      while offset < blockDim.x do
		tmp = sdata[tid]
		if tid >= offset do
          tmp = unq(combine_q)
		end
		__syncthreads()
		sdata[tid] = tmp
		__syncthreads()
		offset = offset * 2
      end

      if i < arr_len do
		result_array[i] = sdata[tid]
      end
      if tid == blockDim.x - 1 do
		block_sums[blockIdx.x] = sdata[tid]
      end
	end
  end

  def scan_add_kernel(func, seed) do
	offset_q = expand_funcall(
      {[]},
      func,
      [Macros.myquote do block_sums[blockIdx.x - 1] end,
       Macros.myquote do result_array[i] end]
	)
	kblock = Macros.myquote do
      i = blockIdx.x * blockDim.x + threadIdx.x
      if blockIdx.x > 0 do
		if i < arr_len do
          result_array[i] = unq(offset_q)
		end
      end
	end
	define_kernel(seed, :scan_add, [:result_array, :block_sums, :arr_len], kblock)
  end

  def scan_materialized(func, init, arr, n) do
	threads = 256
	nblocks = div(n + threads - 1, threads)
	seed = {:materialized, func, init}

	init_q = expand_inner({[]}, init)
	load_q = Macros.myquote do scan_in[index] end
	kblock = scan_block_kblock(init_q, load_q, scan_combine_q({[]}, func))
	kernel = define_kernel(
	  seed,
	  :scan_block,
	  [:scan_in, :arr_len, :result_array, :block_sums],
	  kblock
	)

	result = PolyHok.new_gnx(Nx.iota({n}, type: :f32))
	sums = PolyHok.new_gnx(Nx.iota({nblocks}, type: :f32))
	PolyHok.spawn(kernel, {nblocks, 1, 1}, {threads, 1, 1}, [arr, n, result, sums])

	if nblocks > 1 do
      sums = scan_materialized(func, init, sums, nblocks)
      add_kernel = scan_add_kernel(func, seed)
      PolyHok.spawn(add_kernel, {nblocks, 1, 1}, {threads, 1, 1}, [result, sums, n])
	end
	result
  end

  defp infer_freevar_type(value) do
    case value do
      {:nx, _, _, _, _} -> :array
	  {:anon, _, _}  -> :function
	  {:closure, _, _, _, _}  -> :function
      value when is_number(value) -> :scalar
      _ -> raise "what the is this #{value}"
    end
  end

  def callkern(gamma, blk, freevars, len_vars) do
    gamma =
      Enum.zip(gamma, freevars)
      |> Enum.map(fn
           {{name, :free_var, :unknown}, value} ->
             {name, :free_var, infer_freevar_type(value)}
           {entry, _value} ->
             entry
         end)
	#blk = optimize(blk)

	case blk do
	  {:scan, arrarg, init, func} ->
		env = Enum.zip(Enum.map(gamma, &elem(&1, 0)), freevars) |> Map.new
		[first | rest] = len_vars
		n = array_length(env[first])
		Enum.each(rest, fn v ->
		  array_length(env[v]) == n or raise ArgumentError, "scan arguments have different lengths"
		end)

		threads = 256
		nblocks = div(n + threads - 1, threads)

		init_q = expand_inner({gamma}, init)
		load_q = expand_funcall({gamma}, func, [init_q, expand_inner({gamma}, arrarg)])
		combine_q = scan_combine_q({gamma}, func)
		kblock = scan_block_kblock(init_q, load_q, combine_q)

		free_names = Enum.map(gamma, &elem(&1, 0))
		scan_kernel = define_kernel(
		  {gamma, blk}, :scan_fused,
		  free_names ++ [:arr_len, :result_array, :block_sums],
		  kblock
		)

		result = PolyHok.new_gnx(Nx.iota({n}, type: :f32))
		sums = PolyHok.new_gnx(Nx.iota({nblocks}, type: :f32))
		PolyHok.spawn(scan_kernel, {nblocks, 1, 1}, {threads, 1, 1}, freevars ++ [n, result, sums])

		if nblocks > 1 do
		  sums = scan_materialized(func, init, sums, nblocks)
		  add_kernel = scan_add_kernel(func, {gamma, blk})
		  PolyHok.spawn(add_kernel, {nblocks, 1, 1}, {threads, 1, 1}, [result, sums, n])
		end
		result
	  {:reduce, arrarg, init, func} ->
		env = Enum.zip(Enum.map(gamma, &elem(&1, 0)), freevars) |> Map.new
		[first | rest] = len_vars
		n = array_length(env[first])
		Enum.each(rest, fn v ->
		  array_length(env[v]) == n or raise ArgumentError, "map arguments have different lengths"
		end)
		idelem = init

		sum_expr = expand_funcall(
		  {gamma},
		  func,
		  [Macros.myquote do sum end, expand_inner({gamma}, arrarg)]
		)
		sdata_expr = expand_funcall(
		  {gamma},
		  func,
		  [Macros.myquote do sdata[tid] end, Macros.myquote do sdata[tid + stride] end]
		)

		kblock = Macros.myquote do
		  __shared__ sdata[256]
		  tid = threadIdx.x
		  i = blockIdx.x * blockDim.x * 2 + tid
		  index = 0
		  
		  sum = 0.0
		  sum = unq(idelem)
		  
		  if i < arr_len do
			index = i
			sum = unq(sum_expr)
		  end

		  if i + blockDim.x < arr_len do
				 index = i + blockDim.x
				 sum = unq(sum_expr)
		  end

		  sdata[tid] = sum

		  __syncthreads()

		  # tree reduction
		  stride = blockDim.x / 2
		  while stride > 0 do
			if tid < stride do
			  sdata[tid] = unq(sdata_expr)
			  #sdata[tid] = sdata[tid] * sdata[tid + stride]
			end

			__syncthreads()
			stride = stride / 2
		  end

		  if tid == 0 do
			#result_array[blockIdx.x] = sdata[0]
			result_array[0] = sdata[0]
		  end
		end

        mname = "GeneratedModuleName_#{:erlang.phash2({gamma, blk})}"
        mmod = String.to_atom(mname)
        mmod_quote = {:__aliases__, [alias: false], [mmod]}
		kernel_args = gamma |>
		  Enum.filter(fn {_, type, _} -> type == :free_var end) |>
		  Enum.map(fn {x, :free_var, _type} -> {:free_var, x} end)
		kernel_args = kernel_args ++ [{:arr_len}, {:result}]
		literal_kernel_args = kernel_args |> Enum.map(
		  fn {:arr_len}     -> {:arr_len, [], nil}
			{:result}      -> {:result_array, [], nil}
			{:free_var, x} -> {x, [], nil}
		  end
		)
        kheader = {:kname, [], literal_kernel_args}

        q = Macros.myquote do
		  require PolyHok
		  PolyHok.defmodule unq(mmod_quote) do
            defk unq(kheader) do
			  unq(kblock)
            end
		  end
        end
        Code.eval_quoted(q)

		threadsPerBlock = 256
        blocksPerGrid = div(n + threadsPerBlock - 1, threadsPerBlock)
        #numberOfBlocks = blocksPerGrid
        numberOfBlocks = blocksPerGrid

		result = PolyHok.new_gnx(Nx.iota({1}, type: :f32))
		PolyHok.spawn(
		  Function.capture(mmod, :kname, length(kernel_args)),
		  {numberOfBlocks, 1, 1},
		  {threadsPerBlock, 1, 1},
		  freevars ++ [n, result]
		)
		result
	  {:map, args, func} ->
        env = Enum.zip(Enum.map(gamma, &elem(&1, 0)), freevars) |> Map.new
        [first | rest] = len_vars
        n = array_length(env[first])
        Enum.each(rest, fn v ->
		array_length(env[v]) == n or raise ArgumentError, "map arguments have different lengths"
        end)

        args_q = Enum.map(args, fn x -> expand_inner({gamma}, x) end)
        funcall_q  = expand_funcall({gamma}, func, args_q)
        given_stride = 1 # dont remember what this is
        kblock = Macros.myquote do
		tid = 0
		index = 0
		tid = blockIdx.x * blockDim.x + threadIdx.x
		n_threads = blockDim.x * gridDim.x
		for index in range(tid, arr_len / unq(given_stride), n_threads) do
			result_array[index] = unq(funcall_q)
		end
        end

        mname = "GeneratedModuleName_#{:erlang.phash2({gamma, blk})}"
        mmod = String.to_atom(mname)
        mmod_quote = {:__aliases__, [alias: false], [mmod]}
		kernel_args = gamma |>
		Enum.filter(fn {_, type, _} -> type == :free_var end) |>
		Enum.map(fn {x, :free_var, _type} -> {:free_var, x} end)
		kernel_args = kernel_args ++ [{:arr_len}, {:result}]
		literal_kernel_args = kernel_args |> Enum.map(
		  fn {:arr_len}     -> {:arr_len, [], nil}
		    {:result}      -> {:result_array, [], nil}
		    {:free_var, x} -> {x, [], nil}
		  end
		)
        kname_str = "GeneratedKernelName_#{:erlang.phash2({gamma, blk})}"
		kname = String.to_atom(kname_str)
        kheader = {kname, [], literal_kernel_args}

        q = Macros.myquote do
		  require PolyHok
		  PolyHok.defmodule unq(mmod_quote) do
			defk unq(kheader) do
			  unq(kblock)
			end
		  end
        end
        Code.eval_quoted(q)

		result = PolyHok.new_gnx(Nx.iota({n}, type: :f32))
		threadsPerBlock = 256
		blocksPerGrid = div(n + threadsPerBlock - 1, threadsPerBlock)
		numberOfBlocks = blocksPerGrid
		PolyHok.spawn(
		  Function.capture(mmod, kname, length(kernel_args)),
		  {numberOfBlocks, 1, 1},
		  {threadsPerBlock, 1, 1},
		  freevars ++ [n, result]
		)
		result
	end
  end

  def length_vars(expr) do
    case expr do
      {:var, x} -> [x]
      {:map, args, _func} -> Enum.flat_map(args, &length_vars/1)
      {:reduce, arg, _acc, _func} -> length_vars(arg)
      {:call, _f, args} -> Enum.flat_map(args, &length_vars/1)
	  {:scan, arg, _init, _func} -> length_vars(arg)
	  {:all, arg} -> length_vars(arg)
	  {:gather, _src, idx} -> length_vars(idx)
      _ -> raise "wow"
    end |> Enum.uniq
  end
  
  def array_length(v) do
    case v do
      %Nx.Tensor{} -> Nx.size(v)
	  {:nx, _type, shape, _name, _ref} ->
		{n} = shape
		n
      _ -> raise "array_length: don't know how to get the length of #{inspect(v)}"
    end
  end

  defmacro block(do: blk) do
    blk = preprocess(blk)
    free_vars = get_free_vars(blk, [])
    len_vars = length_vars(blk)
    gamma = Enum.map(
      free_vars,
      fn {type, x} ->
        case type do
          :var      -> {x, :free_var, :unknown}
          :function -> {x, :free_var, :function}
        end
      end
    )
    quote do
      Atiph.callkern(
        unquote(Macro.escape(gamma)),
        unquote(Macro.escape(blk)),
        unquote(
		  Enum.map(
			free_vars,
			fn
			  {:var, s} -> {s, [], nil}
			  {:function, f} -> f
			end
		  )
		),
        unquote(Macro.escape(len_vars))
      )
    end
  end
end
