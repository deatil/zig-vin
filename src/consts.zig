const std = @import("std");

const lex = @import("lexer.zig");
const ast = @import("ast.zig");
const args_mod = @import("args.zig");
const errors = @import("errors.zig");
const value = @import("value.zig");
const parser_mod = @import("parser.zig");

const Error = errors.Error;
const ValueError = errors.ValueError;
const Ctx = args_mod.Ctx;
const Args = args_mod.Args;
const Value = value.Value;
const Token = lex.Token;
const Node = ast.Node;

pub const FilterFn = *const fn (ctx: *Ctx, input: Value, args: Args) Error!Value;
pub const TestFn = *const fn (ctx: *Ctx, input: Value, args: Args) Error!bool;
pub const GlobalFn = *const fn (ctx: *Ctx, args: Args) Error!Value;
pub const MethodFn = *const fn (ctx: *Ctx, input: Value, args: Args) Error!Value;
pub const FunctionFn = *const fn (ctx: *Ctx, args: Args) ValueError!Value;
pub const TagFn = *const fn (parser: *parser_mod.Parser, kw: Token, rest: []const Token) Error!Node;
