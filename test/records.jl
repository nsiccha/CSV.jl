using Test, CSV, DataStrings, CodecZlib, Tables, Random

@testset "qualified record API" begin
    @test only(CSV.Records(IOBuffer("x"))) isa CSV.Record
    for name in (:Record, :Records)
        @test !Base.isexported(CSV, name)
        @static if VERSION >= v"1.11"
            @test Base.ispublic(CSV, name)
        end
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
