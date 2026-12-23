using System.Collections.ObjectModel;
using System.Globalization;
using System.Text;

namespace Riffle;

/// <summary>A loaded, immutable Riffle schema (SCHEMA_SPEC.md 0.1.0). Safe to reuse concurrently.</summary>
public sealed class RiffleSchema
{
    private static readonly Lazy<string> MetaSchemaTextLazy = new(
        LoadMetaSchemaText,
        LazyThreadSafetyMode.ExecutionAndPublication);

    private static readonly Lazy<RiffleSchema> MetaSchemaLazy = new(
        CreateMetaSchema,
        LazyThreadSafetyMode.ExecutionAndPublication);

    private readonly RiffleMap _document;
    private readonly RiffleMap _root;
    private readonly SchemaValidator _validator;
    private readonly int _maxDepth;

    private RiffleSchema(RiffleMap document, int maxDepth)
    {
        _document = document;
        _root = SchemaNodes.MapMember(document, "root")!;
        RiffleMap? definitions = SchemaNodes.MapMember(document, "definitions");
        Dictionary<RiffleMap, CompiledPattern?> patterns = [];
        Dictionary<RiffleMap, CompiledPattern?> keyPatterns = [];
        List<RiffleValue> stack = [document];
        while (stack.Count > 0)
        {
            RiffleValue value = stack[^1];
            stack.RemoveAt(stack.Count - 1);
            if (value is RiffleMap map)
            {
                Precompile(map, "pattern", patterns);
                Precompile(map, "keyPattern", keyPatterns);
                foreach (RiffleValue child in map.Values)
                {
                    stack.Add(child);
                }
            }
            else if (value is RiffleArray array)
            {
                for (int i = array.Count - 1; i >= 0; i--)
                {
                    stack.Add(array[i]);
                }
            }
        }
        _validator = new SchemaValidator(definitions, patterns, keyPatterns, false);
        _maxDepth = maxDepth;
    }

    /// <summary>The embedded meta-schema text of SCHEMA_SPEC.md §15.</summary>
    public static string MetaSchemaText => MetaSchemaTextLazy.Value;

    /// <summary>The schema document this schema was loaded from.</summary>
    public RiffleMap Document => _document;

    /// <summary>Parses and loads a schema document from UTF-8 bytes (§11).</summary>
    public static RiffleSchema Load(ReadOnlySpan<byte> input, RiffleOptions? options = null)
    {
        IReadOnlyList<RiffleMap> documents = RiffleCodec.Parse(input, options);
        if (documents.Count != 1)
        {
            throw new RiffleDocumentCountException(documents.Count);
        }
        return FromDocument(documents[0], options);
    }

    /// <summary>Parses and loads a schema document from host text (§11).</summary>
    public static RiffleSchema Load(string input, RiffleOptions? options = null)
    {
        IReadOnlyList<RiffleMap> documents = RiffleCodec.Parse(input, options);
        if (documents.Count != 1)
        {
            throw new RiffleDocumentCountException(documents.Count);
        }
        return FromDocument(documents[0], options);
    }

    /// <summary>Loads a schema from a document that is already parsed or built in code (§11).</summary>
    public static RiffleSchema FromDocument(RiffleMap document, RiffleOptions? options = null)
    {
        ArgumentNullException.ThrowIfNull(document);
        int maxDepth = RiffleOptions.Resolve(options);
        if (SchemaNodes.TreeDepth(document) > maxDepth)
        {
            throw new RiffleLimitException(
                string.Create(CultureInfo.InvariantCulture, $"the schema document nests deeper than the limit {maxDepth}"));
        }
        RifflePath rootPath = document.Path ?? RifflePath.Root;
        // Phase 1: version.
        RiffleValue? version = document.Member("riffleSchema");
        if (version is null)
        {
            throw new RiffleSchemaException(
            [
                new Problem(
                    ProblemCategory.MISSING,
                    rootPath.Child("riffleSchema"),
                    document.Location,
                    "the schema has no riffleSchema key"),
            ]);
        }
        if (version is not RiffleString versionText ||
            !string.Equals(versionText.Value, "0.1.0", StringComparison.Ordinal))
        {
            throw new RiffleSchemaException(
            [
                new Problem(
                    ProblemCategory.UNSUPPORTED_VERSION,
                    rootPath.Child("riffleSchema"),
                    version.Location,
                    "riffleSchema must be 0.1.0"),
            ]);
        }
        // Phase 2: structure against the meta-schema.
        IReadOnlyList<Problem> structural = MetaSchemaLazy.Value.Validate(document);
        if (structural.Count > 0)
        {
            throw new RiffleSchemaException(structural);
        }
        // Phase 3: semantics.
        IReadOnlyList<Problem> semantic = new SemanticChecker(document).Run();
        if (semantic.Count > 0)
        {
            throw new RiffleSchemaException(semantic);
        }
        return new RiffleSchema(document, maxDepth);
    }

    /// <summary>
    /// Validates a value against the root node and returns every problem in the order of §12; an
    /// empty list means the value is valid.
    /// </summary>
    public IReadOnlyList<Problem> Validate(RiffleValue value)
    {
        ArgumentNullException.ThrowIfNull(value);
        if (SchemaNodes.TreeDepth(value) > _maxDepth)
        {
            throw new RiffleLimitException(
                string.Create(CultureInfo.InvariantCulture, $"the value nests deeper than the limit {_maxDepth}"));
        }
        List<Problem> problems = [];
        _validator.Validate(value, _root, value.Path ?? RifflePath.Root, problems);
        return new ReadOnlyCollection<Problem>(problems);
    }

    /// <summary>
    /// Validates a document and returns a new tree with absent optional defaults filled in (§13).
    /// Throws <see cref="RiffleValidationException"/> when the document is invalid.
    /// </summary>
    public RiffleMap ApplyDefaults(RiffleMap document)
    {
        ArgumentNullException.ThrowIfNull(document);
        IReadOnlyList<Problem> problems = Validate(document);
        if (problems.Count > 0)
        {
            throw new RiffleValidationException(problems);
        }
        return (RiffleMap)Fill(document, _root, document.Path ?? RifflePath.Root, 0);
    }

    /// <summary>Validates every document of a stream against this schema (§12 Streams).</summary>
    public IReadOnlyList<DocumentProblem> ValidateDocuments(IReadOnlyList<RiffleMap> documents) =>
        ValidateDocuments(documents, this);

    /// <summary>Applies defaults to every document of a stream atomically (§13 Streams).</summary>
    public IReadOnlyList<RiffleMap> ApplyDefaultsDocuments(IReadOnlyList<RiffleMap> documents) =>
        ApplyDefaultsDocuments(documents, this);

    /// <summary>Validates every document of a stream against one shared schema.</summary>
    public static IReadOnlyList<DocumentProblem> ValidateDocuments(
        IReadOnlyList<RiffleMap> documents,
        RiffleSchema schema)
    {
        ArgumentNullException.ThrowIfNull(documents);
        ArgumentNullException.ThrowIfNull(schema);
        return ValidateDocumentsCore(documents, SelectSchemas(documents, schema));
    }

    /// <summary>Validates every document of a stream against a positional schema list.</summary>
    public static IReadOnlyList<DocumentProblem> ValidateDocuments(
        IReadOnlyList<RiffleMap> documents,
        IReadOnlyList<RiffleSchema> schemas)
    {
        ArgumentNullException.ThrowIfNull(documents);
        ArgumentNullException.ThrowIfNull(schemas);
        return ValidateDocumentsCore(documents, SelectSchemas(documents, schemas));
    }

    /// <summary>Applies defaults to every document of a stream against one shared schema.</summary>
    public static IReadOnlyList<RiffleMap> ApplyDefaultsDocuments(
        IReadOnlyList<RiffleMap> documents,
        RiffleSchema schema)
    {
        ArgumentNullException.ThrowIfNull(documents);
        ArgumentNullException.ThrowIfNull(schema);
        return ApplyDefaultsDocumentsCore(documents, SelectSchemas(documents, schema));
    }

    /// <summary>Applies defaults to every document of a stream against a positional schema list.</summary>
    public static IReadOnlyList<RiffleMap> ApplyDefaultsDocuments(
        IReadOnlyList<RiffleMap> documents,
        IReadOnlyList<RiffleSchema> schemas)
    {
        ArgumentNullException.ThrowIfNull(documents);
        ArgumentNullException.ThrowIfNull(schemas);
        return ApplyDefaultsDocumentsCore(documents, SelectSchemas(documents, schemas));
    }

    private static string LoadMetaSchemaText()
    {
        using Stream? stream = typeof(RiffleSchema).Assembly.GetManifestResourceStream(
            "Riffle.Resources.meta-schema.riffle");
        if (stream is null)
        {
            throw new InvalidOperationException("the embedded meta-schema resource is missing");
        }
        using MemoryStream memory = new();
        stream.CopyTo(memory);
        return new UTF8Encoding(false, true).GetString(memory.ToArray());
    }

    private static RiffleSchema CreateMetaSchema()
    {
        RiffleMap document = RiffleCodec.ParseOne(MetaSchemaText);
        return new RiffleSchema(document, RiffleOptions.MaxDepthLimit);
    }

    private static void Precompile(
        RiffleMap node,
        string key,
        Dictionary<RiffleMap, CompiledPattern?> cache)
    {
        if (!node.ContainsKey(key))
        {
            return;
        }
        string? source = SchemaNodes.Text(node, key);
        CompiledPattern? compiled = null;
        if (source is not null)
        {
            try
            {
                compiled = CompiledPattern.Compile(source);
            }
            catch (PatternException)
            {
                compiled = null;
            }
        }
        cache[node] = compiled;
    }

    private static RiffleValue CopyDefault(RiffleValue value, RifflePath path)
    {
        return value switch
        {
            RiffleString text => new RiffleString(text.Value, null, path),
            RiffleNull => new RiffleNull(null, path),
            RiffleMap map => new RiffleMap(
                map.Entries.Select(entry => new KeyValuePair<string, RiffleValue>(
                    entry.Key,
                    CopyDefault(entry.Value, path.Child(entry.Key)))),
                null,
                path),
            RiffleArray array => new RiffleArray(
                array.Items.Select((item, index) => CopyDefault(item, path.Index(index))),
                null,
                path),
            _ => throw new RiffleException("a default value is not a Riffle value"),
        };
    }

    private RiffleValue Fill(RiffleValue value, RiffleMap start, RifflePath path, int depth)
    {
        if (value is RiffleString or RiffleNull)
        {
            return value;
        }
        RiffleMap? node = _validator.Select(value, start, path, null);
        if (node is null || SchemaNodes.TypeOf(node) == "any")
        {
            return value;
        }
        if (value is RiffleArray array)
        {
            RiffleMap? items = SchemaNodes.MapMember(node, "items");
            if (SchemaNodes.TypeOf(node) != "array" || items is null)
            {
                return value;
            }
            bool arrayChanged = false;
            List<RiffleValue> filled = new(array.Count);
            for (int i = 0; i < array.Count; i++)
            {
                RiffleValue result = FillChild(array[i], items, path.Index(i), depth + 1);
                if (!ReferenceEquals(result, array[i]))
                {
                    arrayChanged = true;
                }
                filled.Add(result);
            }
            return arrayChanged ? new RiffleArray(filled, array.Location, array.Path ?? path) : value;
        }
        RiffleMap map = (RiffleMap)value;
        if (SchemaNodes.TypeOf(node) != "map")
        {
            return value;
        }
        RiffleMap? keys = SchemaNodes.MapMember(node, "keys");
        RiffleMap? otherKeys = SchemaNodes.MapMember(node, "otherKeys");
        bool mapChanged = false;
        List<KeyValuePair<string, RiffleValue>> entries = [];
        foreach (KeyValuePair<string, RiffleValue> entry in map.Entries)
        {
            RiffleMap? memberNode = SchemaNodes.MapMember(keys, entry.Key) ?? otherKeys;
            RiffleValue result = memberNode is null
                ? entry.Value
                : FillChild(entry.Value, memberNode, path.Child(entry.Key), depth + 1);
            if (!ReferenceEquals(result, entry.Value))
            {
                mapChanged = true;
            }
            entries.Add(new KeyValuePair<string, RiffleValue>(entry.Key, result));
        }
        if (keys is not null)
        {
            foreach (KeyValuePair<string, RiffleValue> entry in keys.Entries)
            {
                if (entry.Value is RiffleMap memberNode &&
                    !map.ContainsKey(entry.Key) &&
                    memberNode.Member("default") is RiffleValue defaultValue)
                {
                    RiffleValue inserted = CopyDefault(defaultValue, path.Child(entry.Key));
                    entries.Add(new KeyValuePair<string, RiffleValue>(
                        entry.Key,
                        FillChild(inserted, memberNode, path.Child(entry.Key), depth + 1)));
                    mapChanged = true;
                }
            }
        }
        return mapChanged ? new RiffleMap(entries, map.Location, map.Path ?? path) : value;
    }

    private RiffleValue FillChild(RiffleValue value, RiffleMap node, RifflePath path, int depth)
    {
        if (value is RiffleMap or RiffleArray && depth > _maxDepth)
        {
            throw new RiffleLimitException(
                string.Create(CultureInfo.InvariantCulture, $"filling defaults would nest deeper than the limit {_maxDepth}"));
        }
        return Fill(value, node, path, depth);
    }

    private static RiffleSchema[] SelectSchemas(IReadOnlyList<RiffleMap> documents, RiffleSchema schema)
    {
        RiffleSchema[] selected = new RiffleSchema[documents.Count];
        Array.Fill(selected, schema);
        return selected;
    }

    private static RiffleSchema[] SelectSchemas(IReadOnlyList<RiffleMap> documents, IReadOnlyList<RiffleSchema> schemas)
    {
        if (schemas.Count != documents.Count)
        {
            throw new RiffleConfigurationException(
                string.Create(
                    CultureInfo.InvariantCulture,
                    $"the schema list holds {schemas.Count} schemas for {documents.Count} documents"));
        }
        RiffleSchema[] selected = new RiffleSchema[documents.Count];
        for (int i = 0; i < schemas.Count; i++)
        {
            selected[i] = schemas[i] ?? throw new RiffleConfigurationException(
                string.Create(CultureInfo.InvariantCulture, $"no schema is selected for document {i}"));
        }
        return selected;
    }

    private static void PreflightDocuments(IReadOnlyList<RiffleMap> documents)
    {
        for (int i = 0; i < documents.Count; i++)
        {
            if (documents[i] is null)
            {
                throw new ArgumentNullException(nameof(documents), "a stream document cannot be null");
            }
        }
    }

    private static IReadOnlyList<DocumentProblem> ValidateDocumentsCore(
        IReadOnlyList<RiffleMap> documents,
        RiffleSchema[] schemas)
    {
        PreflightDocuments(documents);
        List<DocumentProblem> problems = [];
        for (int i = 0; i < documents.Count; i++)
        {
            IReadOnlyList<Problem> documentProblems;
            try
            {
                documentProblems = schemas[i].Validate(documents[i]);
            }
            catch (RiffleLimitException error)
            {
                throw new RiffleLimitException(
                    string.Create(CultureInfo.InvariantCulture, $"document {i}: {error.Message}"),
                    i);
            }
            foreach (Problem problem in documentProblems)
            {
                problems.Add(new DocumentProblem(i, problem));
            }
        }
        return new ReadOnlyCollection<DocumentProblem>(problems);
    }

    private static IReadOnlyList<RiffleMap> ApplyDefaultsDocumentsCore(
        IReadOnlyList<RiffleMap> documents,
        RiffleSchema[] schemas)
    {
        IReadOnlyList<DocumentProblem> problems = ValidateDocumentsCore(documents, schemas);
        if (problems.Count > 0)
        {
            throw new RiffleStreamValidationException(problems);
        }
        List<RiffleMap> results = new(documents.Count);
        for (int i = 0; i < documents.Count; i++)
        {
            try
            {
                results.Add(schemas[i].ApplyDefaults(documents[i]));
            }
            catch (RiffleLimitException error)
            {
                throw new RiffleLimitException(
                    string.Create(CultureInfo.InvariantCulture, $"document {i}: {error.Message}"),
                    i);
            }
        }
        return results.AsReadOnly();
    }
}
