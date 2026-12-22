using Test, CSV, DataStrings, CodecZlib, Tables, Random, Dates

@testset "qualified record API" begin
    @test only(CSV.Records(IOBuffer("x"))) isa CSV.Record
    for name in (:Record, :Records, :typedrecords)
        @test !Base.isexported(CSV, name)
        @static if VERSION >= v"1.11"
            @test Base.ispublic(CSV, name)
        end
    end
end

@testset "typed records retain source positions and match File" begin
    function checktyped(raw; delim=',', chunkbytes=1, opts...)
        bytes = Vector{UInt8}(codeunits(raw))
        records = CSV.Records(bytes; delim, chunkbytes, opts...)
        original = collect.(records)
        t = CSV.typedrecords(records)
        f = CSV.File(bytes; delim, on_error=:collect, opts...)
        @test length(t) == length(records)
        @test eachindex(t) == eachindex(records)
        @test isequal(collect.(records), original)
        @test bytes == codeunits(raw)
        n = 0
        for (i, row) in enumerate(t)
            row === nothing && continue
            n += 1
            @test row.record === records[i]
            @test row.rownumber == n
            @test length(row.values) == min(length(records[i]), length(names(f)))
            for j in eachindex(names(f))
                expected = Tables.getcolumn(f[n], j)
                @test typeof(t[i, j]) === typeof(expected)
                @test isequal(t[i, j], expected)
                j <= length(row.values) && @test isequal(row.values[j], expected)
            end
        end
        @test n == length(f)
        return t
    end

    raw = "\ufeff\r\nid,id,amount,day,x,y\r\n007,007,10.00,2025-01-01,,\"\"\r\n" *
          "008,late,10.25,2025-01-02\r\n\r\n009,\"one\ntwo\"\n009,\"one\ntwo\",,,,tail,extra"
    t = checktyped(raw)
    @test findall(isnothing, collect(t)) == [1, 2, 5]
    @test t[2, 1] === t[5, 1] === nothing
    @test t[3].record[3] == "10.00"
    @test t[3, 3] === 10.0
    @test isequal(collect(t[3].values), Any[7, "007", 10.0, Date(2025, 1, 1), missing, ""])
    @test t[4, 6] === missing
    @test t[6].record.lines == 6:7
    @test t[end].rownumber == 4
    @test t[end, end] == "tail"
    @test t[end].record[7] == "extra"
    @test_throws BoundsError t[0]
    @test_throws BoundsError t[length(t) + 1, 1]
    @test_throws BoundsError t[4, 0]
    @test_throws BoundsError t[7, 7]
    @test_throws BoundsError t[7].values[7]
    @test_throws BoundsError t[4].values[5]

    for raw in ("", "\ufeff", "\r\n\n", "\nname\n\n")
        @test all(isnothing, checktyped(raw))
    end
    checktyped("n||s\n1||[a||b]\n2||[a]]b]\n2||[a]]b]\n"; delim="||",
               openquotechar='[', closequotechar=']')
    checktyped("n;s\n 1 ;\"hi\\\"!\"\n; \n\n2;NA\n"; delim=';', escapechar='\\')
    checktyped("s\n\"\"\n\ntext\n \n"; quoted=false)
    for q in (' ', '\t')
        checktyped("n,s\n$(q)1$q,$(q)x,y$q\n2,$(q)a$q$(q)b$q\n\n,$q$q\n"; quotechar=q)
    end
    checktyped("id,flag,time,big\n1,true,07:50:05,9223372036854775808\n2,false,12:00:00,-1\n")

    # These conflicts miss the sample. Widening a timestamp to microseconds
    # must revisit a finer earlier value even when it was in another chunk.
    rows = fill("007,1,2025-01-01T10:00:00,2025-01-01T10:00:00", 160)
    rows[2] = "007,1,2025-01-01T10:00:00.123456789"
    rows[159] = "word,1.25,9999-12-31T23:59:59,9999-12-31T23:59:59"
    for cb in (1, 1 << 20)
        late = checktyped("a,b,c,d\n" * join(rows, '\n'); chunkbytes=cb)
        @test late[2, 1] == "007"
        @test late[2, 2] === 1.0
        @test late[3, 3] == "2025-01-01T10:00:00.123456789"
        @test late[3, 4] === missing
    end
end

@testset "typed records scale with present fields" begin
    for full in (false, true)
        sizes = Int[]
        for n in (256, 512, 1024, 2048)
            raw = join(fill("h", n), ',') * "\n" *
                  (full ? join(fill("2", n), ',') : "2") * "\n" * repeat("1\n", n - 1)
            rs = CSV.Records(IOBuffer(raw); chunkbytes=32)
            t = CSV.typedrecords(rs)
            @test length(t) == n + 1
            @test sum(length(row.values) for row in t if row !== nothing) == (full ? 2n-1 : n)
            @test t[2, n] === (full ? Int64(2) : missing)
            @test t[n+1, n] === missing
            push!(sizes, Base.summarysize(t))
        end
        @test all(sizes[i+1] < 2.5sizes[i] for i in 1:3)
    end
end

@testset "lossless ragged records" begin
    raw = "\ufeffpreamble\r\n\r\na;\"\";;\r\n\"multi\r\nline\";\"say \"\"hi\"\"\"\nrepeat;1\nrepeat;1\ntail"
    expected = [Any["preamble"], Any[missing], Any["a", "", missing, missing],
                Any["multi\r\nline", "say \"hi\""], Any["repeat", "1"],
                Any["repeat", "1"], Any["tail"]]
    bytes = Vector{UInt8}(codeunits(raw))
    original = copy(bytes)
    for fastindex in (false, true), parallel in (false, true), chunkbytes in (1, 7, 64, 1024)
        rs = CSV.Records(bytes; delim=';', fastindex, parallel, chunkbytes, ntasks=2)
        @test rs isa AbstractVector{CSV.Record}
        @test eltype(first(rs)) == Union{Missing, DataString}
        @test isequal(collect.(rs), expected)
        @test getproperty.(rs, :number) == collect(1:7)
        @test getproperty.(rs, :lines) == [1:1, 2:2, 3:3, 4:5, 6:6, 7:7, 8:8]
        @test first(rs[1].bytes) == 4
        @test last(rs[end].bytes) == length(bytes)
        @test all(last(rs[i].bytes) + 1 == first(rs[i + 1].bytes) for i in 1:6)
        @test vcat((bytes[r.bytes] for r in rs)...) == bytes[4:end]
        @test rs[5] == rs[6] && rs[5].bytes != rs[6].bytes && rs[5].number != rs[6].number
        @test rs[1].source == "<Array>"
        @test propertynames(rs[1]) == (:source, :number, :bytes, :lines)
        @test !Tables.istable(typeof(rs))
        @test_throws BoundsError rs[0]
        @test_throws BoundsError rs[8]
        @test_throws BoundsError rs[3][0]
        @test_throws BoundsError rs[3][5]
        # A physical line beginning inside a quoted field is not a record start.
        interior = first(findfirst("line", raw))
        @test !any(r -> first(r.bytes) == interior, rs)
        @test findfirst(r -> first(r.bytes) == first(rs[5].bytes), rs) == 5
    end
    @test bytes == original

    for raw in ("", "\ufeff")
        @test isempty(CSV.Records(IOBuffer(raw)))
    end
    for (raw, fields, spans, lines) in (
            ("\n", [Any[missing]], [1:1], [1:1]),
            ("\r\n\r\nx\r", [Any[missing], Any[missing], Any["x"]], [1:2, 3:4, 5:6], [1:1, 2:2, 3:3]),
            (",,", [Any[missing, missing, missing]], [1:2], [1:1]),
            ("\"\"", [Any[""]], [1:2], [1:1]),
            ("a\n\n", [Any["a"], Any[missing]], [1:2, 3:3], [1:1, 2:2]),
            (" a ,\" x \" ", [Any[" a ", " x "]], [1:10], [1:1]),
            ("α,β\n", [Any["α", "β"]], [1:6], [1:1]))
        rs = CSV.Records(IOBuffer(raw))
        @test isequal(collect.(rs), fields)
        @test getproperty.(rs, :bytes) == spans
        @test getproperty.(rs, :lines) == lines
    end
    @test isequal(only(CSV.Records(IOBuffer("a||\"b||c\"||||"); delim="||")),
                  ["a", "b||c", missing, missing])
    @test only(CSV.Records(IOBuffer("a,\"x\\\"y\""); escapechar='\\')) == ["a", "x\"y"]
    @test only(CSV.Records(IOBuffer("[a,b],x"); openquotechar='[', closequotechar=']')) == ["a,b", "x"]
    @test only(CSV.Records(IOBuffer("a\"b,\"x"); quoted=false)) == ["a\"b", "\"x"]
    @test only(CSV.Records(IOBuffer("NA,null,0, true"))) == ["NA", "null", "0", " true"]
    @test only(CSV.Records(IOBuffer("#preamble"))) == ["#preamble"]
    @test_throws ArgumentError CSV.Records(IOBuffer("x"); delim="")
    @test_throws ArgumentError CSV.Records(IOBuffer("x"); ntasks=0)
    @test_throws ArgumentError CSV.Records(IOBuffer("x"); chunkbytes=0)
    @test_throws MethodError CSV.Records(IOBuffer("x"); header=false)
    # Records come only from a validated source, never from loose records.
    @test_throws MethodError CSV.Records(collect(CSV.Records(IOBuffer("x"))))
end

@testset "record errors are source ordered" begin
    for raw in ("a,\"unterminated\n", "a,\"x\"tail\n", "a,x\"y\n", "a,x\"\"y\n",
                "\"x\"\"\n", "a,[unterminated")
        kwargs = endswith(raw, "[unterminated") ? (; openquotechar='[', closequotechar=']') : (;)
        for fastindex in (false, true), chunkbytes in (1, 5, 100)
            @test_throws CSV.ParseError CSV.Records(IOBuffer(raw); fastindex, chunkbytes, kwargs...)
        end
    end
    for fastindex in (false, true), chunkbytes in (1, 8, 1024)
        err = try
            CSV.Records(IOBuffer("good,1\n\"bad\"tail,x\nlater,\"open\n"); fastindex, chunkbytes)
        catch e
            e
        end
        @test err isa CSV.ParseError
        @test (err.problem.row, err.problem.col, err.problem.pos) == (2, 1, 8)
        @test err.problem.kind == :invalid_quoted_field
        @test err.source == "<GenericIOBuffer>"
    end
    err = try
        CSV.Records(IOBuffer("good\na,\"open\n"))
    catch e
        e
    end
    @test err.problem.kind == :unclosed_quote
end

@testset "record quotes take precedence over padding" begin
    function recorderror(raw; opts...)
        try
            CSV.Records(IOBuffer(raw); opts...)
        catch e
            e isa CSV.ParseError || rethrow()
            p = e.problem
            return (p.kind, p.row, p.col, p.pos)
        end
        return nothing
    end

    for q in (' ', '\t'), fastindex in (false, true), chunkbytes in (1, 1 << 23)
        opts = (; fastindex, chunkbytes, ntasks=2)
        pad = q == ' ' ? '\t' : ' '
        for dialect in ((; quotechar=q), (; openquotechar=q, closequotechar=']'))
            for raw in ("ok\n$(q)abc\nx,y\n", "ok\n$pad$q", "ok\n$q$(repeat("a", 70))\r\nx,y")
                @test recorderror(raw; opts..., dialect...) == (:unclosed_quote, 2, 1, 4)
            end
        end
        @test recorderror("ok\n$(q)abc$(q)tail"; quotechar=q, opts...) ==
              (:invalid_quoted_field, 2, 1, 4)
        # A bare quote in an earlier field still wins over an unclosed one.
        @test recorderror("ok,a$q\n$(q)open"; quotechar=q, opts...) ==
              (:invalid_quoted_field, 1, 2, 4)

        raw = "$pad$(q)a,b\nc$q$pad,$q$q,,a\n"
        r = only(CSV.Records(IOBuffer(raw); quotechar=q, opts...))
        @test isequal(collect(r), ["a,b\nc", "", missing, "a"])
        @test r.lines == 1:2
        @test r.bytes == 1:ncodeunits(raw)
        @test only(CSV.Records(IOBuffer("$(q)a$q$(q)b$q"); quotechar=q, opts...)) == ["a$(q)b"]
        @test only(CSV.Records(IOBuffer("$(q)a,b]"); openquotechar=q,
                               closequotechar=']', opts...)) == ["a,b"]
        @test only(CSV.Records(IOBuffer("[a,b$q"); openquotechar='[',
                               closequotechar=q, opts...)) == ["a,b"]
        @test only(CSV.Records(IOBuffer("a$(q)b"); delim=q, opts...)) == ["a", "b"]
        @test only(CSV.Records(IOBuffer("$(q)a"); quoted=false, quotechar=q, opts...)) == ["$(q)a"]
    end
end

@testset "a space or tab quote is syntax in every reader" begin
    for q in (' ', '\t')
        pad = q == ' ' ? '\t' : ' '
        raw = "n,s,e,t\n$(q)1$q,$pad$(q)x,y$q$pad,$(q)a$q$(q)b$q,$q$q\n2,x,,NA\n"
        expected = [Any[1, "x,y", "a$(q)b", ""], Any[2, "x", missing, "NA"]]
        opts = (; delim=',', quotechar=q)
        cells(t) = [Any[Tables.getcolumn(r, j) for j in 1:4] for r in Tables.rows(t)]
        for parallel in (false, true)
            @test isequal(cells(CSV.File(IOBuffer(raw); parallel, opts...)), expected)
        end
        @test isequal(cells(CSV.lazy(IOBuffer(raw); types=Dict(:n => Int), opts...)), expected)
        @test isequal(reduce(vcat, cells.(CSV.Chunks(IOBuffer(raw); opts...))), expected)
        schema = Tables.Schema((:n, :s, :e, :t), (Int, String, Union{Missing, String}, String))
        @test isequal(cells(CSV.File(IOBuffer(raw); schema, opts...)), expected)
        @test isequal([collect(Any, (r[j] for j in 1:4)) for r in CSV.Rows(IOBuffer(raw); opts...)],
                      [Any["1", "x,y", "a$(q)b", ""], Any["2", "x", missing, "NA"]])
        t = CSV.typedrecords(CSV.Records(IOBuffer(raw); opts...))
        @test isequal([Any[t[i, j] for j in 1:4] for i in 2:3], expected)

        f = CSV.File(IOBuffer("a,b\n$q$(pad)x$pad$q,$(q)NA$q\n$(pad)y$pad,NA\n");
                     stripwhitespace=true, missingstring="NA", opts...)
        @test f.a == ["x", "y"] && all(ismissing, f.b)
        for (field, oq, cq) in (("$(q)a,b]", q, ']'), ("[a,b$q", '[', q))
            f = CSV.File(IOBuffer("s\n$field\n"); delim=',', openquotechar=oq, closequotechar=cq)
            @test f.s == ["a,b"]
        end
        table = (; s=["x,y", "p$(q)r", "", "$(q)z", "line\nline"], n=1:5)
        io = IOBuffer()
        CSV.write(io, table; quotechar=q)
        f = CSV.File(take!(io); opts...)
        @test f.s == table.s && f.n == table.n
    end
end

@testset "record sources and retained values" begin
    text = repeat("long payload ", 20)
    raw = "\"$text\",\"escaped \"\"quote\"\"\"\n"
    rs = CSV.Records(transcode(GzipCompressor, Vector{UInt8}(codeunits(raw))))
    @test last(only(rs).bytes) == ncodeunits(raw) # offsets in decompressed bytes
    value = only(rs)[1]
    escaped = only(rs)[2]
    rs = nothing
    GC.gc()
    @test value == text
    @test escaped == "escaped \"quote\""
    mktemp() do path, io
        write(io, raw)
        close(io)
        rs = CSV.Records(path)
        @test only(rs).source == path
        @test only(rs)[1] == text
    end
    mktemp() do path, io
        large = repeat(raw, 2048)
        write(io, large)
        close(io)
        for buffer_in_memory in (false, true)
            rs = CSV.Records(path; buffer_in_memory, chunkbytes=1024, ntasks=2)
            @test length(rs) == 2048
            @test last(rs).lines == 2048:2048
            value = last(rs)[1]
            rs = nothing
            GC.gc()
            @test value == text
        end
        @test read(path, String) == large
    end
    io = IOBuffer("prefix\nrow\n")
    seek(io, 7)
    rs = CSV.Records(io)
    @test only(rs).bytes == 1:4 # relative to the supplied stream's remaining bytes
    @test only(rs).lines == 1:1
end

@testset "ragged record storage is linear" begin
    sizes = Int[]
    for n in (128, 256, 512, 1024)
        raw = repeat("x,y\n", n) * join(fill("wide", n), ',') * "\n"
        rs = CSV.Records(IOBuffer(raw); chunkbytes=256)
        @test length(rs) == n + 1
        @test sum(length, rs) == 3n
        @test length(last(rs)) == n
        push!(sizes, Base.summarysize(rs))
    end
    @test all(sizes[i + 1] < 2.5sizes[i] for i in 1:3)
end

@testset "seeded ragged records round trip" begin
    rng = MersenneTwister(72431)
    choices = [missing, "", "x", "α", "a,b", "a\nb", "a\r\nb", "a\rb", "a\"b", "  x  "]
    expected = [rand(rng, choices, rand(rng, 1:15)) for _ in 1:120]
    io = IOBuffer()
    for row in expected
        # Independent fixture encoder: all present values are quoted.
        println(io, join([ismissing(x) ? "" : "\"" * replace(x, "\"" => "\"\"") * "\"" for x in row], ','))
    end
    bytes = take!(io)
    for fastindex in (false, true), chunkbytes in (1, 63, 128, 10000)
        rs = CSV.Records(bytes; fastindex, chunkbytes, ntasks=2)
        @test isequal(collect.(rs), expected)
        @test vcat((bytes[r.bytes] for r in rs)...) == bytes
    end
end
