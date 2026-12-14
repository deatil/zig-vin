# Filters, Tests, and Built-in Functions

zig-vin filters use `|`, tests use `is`, and built-in functions are called directly:

```jinja
{{ name|default('unknown')|upper }}
{% if count is integer and count is divisibleby(2) %}
  {{ range(1, 4)|join(', ') }}
{% endif %}
```

Filter and test names are resolved while compiling templates. Names passed as strings to `map`, `select`, `reject`, `selectattr`, or `rejectattr` are resolved while rendering. Unknown names produce errors rather than being silently ignored.

Filters accept positional and keyword arguments.

## Filters

### Numbers and Formatting

| Filter | Usage and description |
|---|---|
| `abs` | `value\|abs`: returns the absolute value of an integer or float. |
| `float` | `value\|float(default=0.0)`: converts to a float and returns the default if conversion fails. |
| `int` | `value\|int(default=0, base=10)`: converts to an integer and returns the default if conversion fails. Strings support a base from 2 to 36; `base=0` performs prefix-based detection. |
| `round` | `value\|round(precision=0, method='common')`: rounds to the specified precision. `method` may be `common` (banker's rounding), `ceil`, or `floor`. |
| `number_format` | `value\|number_format(decimal_places=0, decimal_point='.', thousands_sep=',')`: formats a number with decimal and thousands separators. |
| `filesizeformat` | `bytes\|filesizeformat`: formats bytes using 1024-based units such as `KB` and `MB`. |
| `view_format` | `count\|view_format`: abbreviates counts using 1000-based units such as `1.2K` and `3.4M`. |

### Strings

| Filter | Usage and description |
|---|---|
| `capitalize` | `value\|capitalize`: uppercases the first character and lowercases the rest. |
| `center` | `value\|center(width=80)`: centers a string in the specified width using spaces. |
| `format` | `format_string\|format(args...)`: applies Python-style `%` formatting, including positional arguments and `%(name)s` mapping arguments. |
| `indent` | `value\|indent(width=4, first=false, blank=false)`: indents lines. `width` may be a number or a custom string. |
| `lower` / `upper` | Converts to lowercase or uppercase. |
| `title` | `value\|title`: converts each title boundary to uppercase and the rest to lowercase. |
| `trim` / `strip` | `value\|trim(chars)` removes characters from both ends. The defaults remove whitespace. |
| `lstrip` / `rstrip` | Removes whitespace from the left or right side. |
| `replace` | `value\|replace(old, new='', count)`: replaces occurrences of `old`; `count` limits replacements. |
| `replace_first` / `replace_last` | `value\|replace_first(from, to)` or `replace_last(from, to)`: replaces the first or last match. |
| `append` / `prepend` | Adds a `suffix` at the end or a `prefix` at the beginning. |
| `reverse` | Reverses a string by Unicode code point or reverses a sequence. |
| `truncate` | `value\|truncate(length=255, killwords=false, end='...', leeway=5)`: truncates a string, normally at a word boundary. |
| `truncatewords` | `value\|truncatewords(length=15, ellipsis='...')`: preserves the specified number of words and appends an ellipsis. |
| `wordcount` | Returns the number of words in a string. |
| `newline_to_br` | Replaces newlines with `<br />`. |
| `strip_html` | Removes HTML tags without collapsing whitespace. |
| `striptags` | Removes tags, decodes common HTML entities, and collapses whitespace. |
| `strip_newlines` | Removes `CR` and `LF` characters. |
| `yesno` | `value\|yesno('yes,no,maybe')`: maps truthy, falsy, and undefined/None values to custom strings. |

### Sequences and Mappings

| Filter | Usage and description |
|---|---|
| `length` / `count` | Returns the length of a string, sequence, or mapping. |
| `first` / `last` | Returns the first or last item. |
| `list` | Converts an iterable to a list. |
| `join` | `items\|join(d='', attribute='name')`: joins items with a separator and optionally extracts an attribute first. |
| `batch` | `items\|batch(linecount, fill_with)`: groups items by row size and optionally pads the final row. |
| `slice` | `items\|slice(slices, fill_with)`: distributes items across the specified number of slices. |
| `sort` | `items\|sort(reverse=false, case_sensitive=false, attribute)`: sorts items, optionally by attribute. String sorting is case-insensitive by default. |
| `min` / `max` | Returns the minimum or maximum item, optionally by attribute. |
| `unique` | `items\|unique(case_sensitive=false, attribute)`: removes duplicates while preserving first occurrence. |
| `sum` | `items\|sum(attribute, start=0)`: sums items or an attribute with a starting value. |
| `items` | Converts a mapping to a sequence of key-value pairs. |
| `dictsort` | `mapping\|dictsort(case_sensitive=false, by='key', reverse=false)`: sorts a mapping by key or value. |
| `map` | `items\|map(attribute='name', default)`: extracts an attribute; or `items|map('lower')`: applies a named filter to each item. |
| `select` / `reject` | Selects or rejects truthy items, or applies a named test such as `items|select('odd')`. |
| `selectattr` / `rejectattr` | Selects or rejects items based on an attribute and optional test arguments. |
| `groupby` | `items\|groupby(attribute, default, case_sensitive=false)`: groups and sorts items by attribute. Groups expose `grouper` and `list`. |

### Escaping and Output

| Filter | Usage and description |
|---|---|
| `default` / `d` | `value\|default('fallback', boolean=false)`: returns the fallback for undefined values, and for falsy values when `boolean=true`. |
| `escape` / `e` | HTML-escapes a value and marks the result safe. |
| `forceescape` | Always HTML-escapes input, even if already marked safe. |
| `safe` | Marks a string as safe. It does not validate or sanitize untrusted content. |
| `string` | Converts a value to a string. |
| `tojson` | `value\|tojson(indent)`: serializes a value as JSON and marks it safe. |
| `xmlattr` | `mapping\|xmlattr(autospace=true)`: renders an escaped XML/HTML attribute string. |
| `pprint` | `value\|pprint(indent=2)`: renders a readable representation. |
| `urlencode` | URL-encodes a string or encodes mappings and key-value pairs as a query string. |
| `urldecode` | Decodes URL encoding; `+` is decoded as a space. |

When `autoescape` is enabled, safe-marked strings bypass HTML escaping. Only mark trusted content with `safe`.

## Tests

Use tests as `value is test`. Tests with arguments support both `value is test(arg)` and `value is test arg`. `is not` negates the result.

| Test | Description |
|---|---|
| `defined` / `undefined` | Checks whether a value is defined. |
| `none` | Checks whether the value is `None`. |
| `boolean` / `true` / `false` | Checks for a boolean value or specifically `true` / `false`. |
| `integer` / `float` / `number` | Checks for an integer, float, or numeric value. `number` accepts booleans. |
| `string` | Checks whether the value is a string. |
| `mapping` | Checks whether the value is a mapping or namespace. |
| `sequence` / `iterable` | Checks for lists, strings, mappings, or namespaces. |
| `escaped` | Checks whether a string is marked safe. |
| `even` / `odd` | Checks whether an integer is even or odd. |
| `divisibleby(n)` | Checks whether an integer is divisible by `n`; zero is rejected. |
| `in(container)` | Checks whether a value occurs in a container. |
| `eq` / `equalto` | Checks equality. |
| `ne` | Checks inequality. |
| `gt` / `greaterthan` | Checks greater-than comparison. |
| `ge` | Checks greater-than-or-equal comparison. |
| `lt` / `lessthan` | Checks less-than comparison. |
| `le` | Checks less-than-or-equal comparison. |
| `upper` / `lower` | Checks whether a string contains letters and has no lowercase or uppercase characters, respectively. |

Examples:

```jinja
{% if user is defined and user.name is string %}
  {{ user.name }}
{% endif %}

{% for n in values|select('divisibleby', 3) %}
  {{ n }}
{% endfor %}
```

## Built-in Global Functions

| Function | Usage and description |
|---|---|
| `range` | `range(stop)` or `range(start, stop[, step])`: generates integers while excluding the stop value. The step cannot be zero. |
| `dict` | `dict(name='eth0', mtu=1500)`: creates a mapping from keyword arguments. |
| `namespace` | `namespace(mapping, key=value, ...)`: creates a mutable namespace. |
| `cycler` | `cycler(*items)`: creates a cycling value provider with `next()`, `current`, and `reset()`. |
| `joiner` | `joiner(sep)`: returns a callable separator: it returns an empty string once, then the separator. |
| `lipsum` | `lipsum(n=1, html=false, min=15, max=30)`: generates placeholder text; `html=true` adds paragraph tags. |
| `include` | `include(template, params, ignore_missing=false, with_context=true)`: loads and renders a template from an expression and returns its output. |

Use `namespace()` to retain state across loop iterations:

```jinja
{% set ns = namespace(total=0) %}
{% for value in values %}
  {% set ns.total = ns.total + value %}
{% endfor %}
{{ ns.total }}
```

## Value Methods

| Value type | Methods |
|---|---|
| String | `upper()`, `lower()`, `title()`, `capitalize()`, `strip()`, `lstrip()`, `rstrip()`, `replace(old, new, count)`, `startswith(prefix)`, `endswith(suffix)`, `count(sub)`, `find(sub)`, `index(sub)`, `split(sep)`, `splitlines()`, `join(items)`, `isdigit()`, `isalpha()`, `removeprefix(prefix)`, `removesuffix(suffix)` |
| Mapping / namespace | `items()`, `keys()`, `values()`, `get(key[, default])` |
| List | `count(value)`, `index(value)` |
| Loop | `cycle(*values)`, `changed(*values)` |

## Registering Custom Filters and Tests

Filter callbacks receive the render context, input value, and arguments, and return a `vin.Value`. Test callbacks return `bool`. Register names before compiling templates:

```zig
fn isPrivate(ctx: *vin.Ctx, input: vin.Value, args: vin.Args) vin.ArgsError!bool {
    _ = ctx;
    _ = args;
    return switch (input) {
        .string => |s| std.mem.startsWith(u8, s.bytes, "10."),
        else => false,
    };
}

try env.addTest("private", isPrivate);
```

```zig
fn addPrefix(ctx: *vin.Ctx, input: vin.Value, args: vin.Args) vin.ArgsError!vin.Value {
    const prefix = args.get(0, "prefix") orelse vin.Value.empty_string;
    const result = try ctx.arena.print("{s}{s}", .{
        try ctx.toStr(prefix),
        try ctx.toStr(input),
    });
    return vin.Value.fromString(result);
}

try env.addFilter("add_prefix", addPrefix);
```

Use `env.banFilter(name)` or `env.banTest(name)` to disable built-in or custom names. Registered names must remain valid for the lifetime of the `Environment`.
