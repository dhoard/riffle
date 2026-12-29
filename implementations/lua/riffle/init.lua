-- Riffle 0.1.0 and Riffle schema version 0.1.0, implemented from the specifications.
local M = {}
M.__version = "0.1.0"

M.errors = require("riffle.errors")
M.model = require("riffle.model")
M.utf8 = require("riffle.utf8")
M.path = require("riffle.path")
M.access = require("riffle.access")
M.parser = require("riffle.parser")
M.writer = require("riffle.writer")

local model = M.model
M.Str = model.str
M.Null = model.null
M.Map = model.map
M.Arr = model.array
M.is_valid_key = model.is_valid_key
M.semantic_equal = model.semantic_equal
M.MAX_DEPTH = model.MAX_DEPTH

M.parse = M.parser.parse
M.parse_one = M.parser.parse_one
M.write = M.writer.write
M.write_text = M.writer.write_text
M.write_one = M.writer.write_one
M.write_one_text = M.writer.write_one_text

M.parse_path = M.path.parse_path
M.render_path = M.path.render_path
M.resolve = M.access.resolve
M.get = M.access.get
M.find = M.access.find
M.exists = M.access.exists
M.as_string = M.access.as_string
M.as_int32 = M.access.as_int32
M.as_int64 = M.access.as_int64
M.as_decimal = M.access.as_decimal
M.as_boolean = M.access.as_boolean
M.as_map = M.access.as_map
M.as_array = M.access.as_array
M.as_null = M.access.as_null
M.is_null = M.access.is_null
M.interpret_int32 = M.access.interpret_int32
M.interpret_int64 = M.access.interpret_int64
M.interpret_decimal = M.access.interpret_decimal
M.interpret_boolean = M.access.interpret_boolean
M.decimal_compare = M.access.decimal_compare

M.pattern = require("riffle.pattern")
M.compile_pattern = M.pattern.compile_pattern
M.PatternError = "pattern"

M.schema = require("riffle.schema")
M.Problem = M.schema.Problem
M.DocumentProblem = M.schema.DocumentProblem
M.load_schema = M.schema.load_schema
M.load_schema_document = M.schema.load_schema_document
M.parse_with_schema = M.schema.parse_with_schema
M.validate_documents = M.schema.validate_documents
M.apply_defaults_documents = M.schema.apply_defaults_documents
M.META_SCHEMA_TEXT = M.schema.META_SCHEMA_TEXT

return M
