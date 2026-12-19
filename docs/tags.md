# Template Tags

zig-vin uses `{{ ... }}` to output expressions, `{# ... #}` for comments, and `{% ... %}` to execute template tags.

## Output, Comments, and Whitespace Control

### Output expressions

```jinja
{{ user.name }}
{{ price * quantity }}
{{ name|upper }}
```

Expressions support attribute and subscript access, operators, conditional expressions, filters, tests, and function calls.

### Comments

```jinja
{# This content is not included in the output #}
```

### Whitespace control

Use `-` in a delimiter to remove adjacent whitespace. Use `+` to preserve whitespace on that side, bypassing `trim_blocks` and `lstrip_blocks`.

```jinja
{%- for item in items %}
  {{ item }}
{%- endfor %}
```

Environment options:

- `trim_blocks`: remove the first newline after a statement tag.
- `lstrip_blocks`: remove leading whitespace from the line start to a statement tag.

## Conditional Tags

### `if` / `elif` / `else`

```jinja
{% if user.is_admin %}
  Administrator
{% elif user.is_member %}
  Member
{% else %}
  Guest
{% endif %}
```

### `unless`

Renders the body when the condition is false:

```jinja
{% unless disabled %}
  Enabled
{% else %}
  Disabled
{% endunless %}
```

### `case` / `when`

Compares an expression against candidate values and renders the first matching branch:

```jinja
{% case status %}
{% when 'ok', 'ready' %}
  OK
{% when 'error' %}
  Error
{% else %}
  Unknown
{% endcase %}
```

## Loops and Control Flow

### `for`

```jinja
{% for item in items %}
  {{ loop.index }}: {{ item }}
{% else %}
  No items
{% endfor %}
```

Supports unpacking, filtering, and recursive loops:

```jinja
{% for name, value in settings %}
  {{ name }}={{ value }}
{% endfor %}

{% for user in users if user.active %}
  {{ user.name }}
{% endfor %}

{% for node in tree recursive %}
  {{ node.name }}
  {{ loop(node.children) }}
{% endfor %}
```

The `for ... if ...` form filters items before iteration. The `else` body runs when no items remain after filtering.

| Loop attribute | Description |
|---|---|
| `loop.index` / `loop.index0` | Current index, starting at 1 or 0. |
| `loop.revindex` / `loop.revindex0` | Reverse index, starting at 1 or 0. |
| `loop.first` / `loop.last` | Whether this is the first or last item. |
| `loop.length` | Total number of items. |
| `loop.previtem` / `loop.nextitem` | Previous or next item; undefined at the boundaries. |
| `loop.depth` / `loop.depth0` | Recursive-loop depth, starting at 1 or 0. |

Use `loop(value)` in a recursive loop to render its body for child items.

### `while`

```jinja
{% while index < 3 %}
  {{ index }}
  {% set index = index + 1 %}
{% endwhile %}
```

Repeats while the condition is true. Supports `break` and `continue`. Iteration is limited by `max_while_iterations`.

### `break` / `continue`

```jinja
{% for item in items %}
  {% if item.skip %}
    {% continue %}
  {% endif %}
  {% if item.stop %}
    {% break %}
  {% endif %}
  {{ item.name }}
{% endfor %}
```

Both tags must be used inside a loop.

## Variables and Expression Execution

### `set`

Inline assignment:

```jinja
{% set greeting = 'hello' %}
{% set user.name = 'Ada' %}
{% set first, second = values %}
```

Block assignment captures rendered block output:

```jinja
{% set title | upper %}
A template title
{% endset %}
```

Assignments inside a loop do not persist outside it. Use `namespace()` to maintain state across iterations.

### `with`

Creates a local scope:

```jinja
{% with total = price * quantity, label = 'Total' %}
  {{ label }}: {{ total }}
{% endwith %}
```

Assignments are processed sequentially, so later expressions can use earlier local variables.

### `do`

Executes an expression without writing its result:

```jinja
{% do logger.write('rendering') %}
```

## Template Inheritance and Blocks

These tags require a loader. Using them without one produces `error.NoLoader`.

### `extends`

Declares a parent template. Only one `extends` tag is allowed per template:

```jinja
{% extends 'base.html' %}
```

The parent name may be an expression. Top-level `set` tags in a child template still execute, although top-level output is suppressed.

### `block`

```jinja
{% block content %}
  Default content
{% endblock %}
```

Blocks support `scoped` and `required` modifiers:

```jinja
{% block row scoped %}
  {{ row.name }}
{% endblock %}

{% block page_title required %}{% endblock %}
```

- Blocks cannot access enclosing loop variables unless declared `scoped`.
- `required` blocks must be overridden by a child template and must have an empty body.
- The end tag may repeat the block name, for example `{% endblock content %}`.

Use `super()` to render a parent block:

```jinja
{% block content %}
  {{ super() }}
{% endblock %}
```

Use `self.block_name()` to invoke a block from the current inheritance chain.

## Including and Rendering Templates

### `include`

```jinja
{% include 'card.html' %}
{% include ['card.html', 'fallback.html'] ignore missing %}
{% include 'card.html' without context %}
```

The first existing template in a candidate list is loaded.

- Default: `with context`.
- `without context`: render from an empty context.
- `ignore missing`: do not fail when no candidate is found.

### `includes`

Like `include`, but provides block overrides:

```jinja
{% includes 'panel.html' %}
  {% block heading %}Custom heading{% endblock %}
  {% block body %}Custom content{% endblock %}
{% endincludes %}
```

The body may contain only block definitions and whitespace. It supports candidate lists and `ignore missing`; the default context mode is `with context`.

### `render`

Renders another template with an isolated context:

```jinja
{% render 'card.html' %}
{% render 'card.html' set title='Network interface', count=3 %}
{% render 'card.html' with user as item %}
{% render 'row.html' for rows as row %}
```

- `set`: pass explicit variable assignments.
- `with`: pass existing variables; optionally rename them with `as`.
- `for`: render once for each item and bind the item to the given target name.

The target template must exist.

## Imports and Macros

### `import`

Executes a template as a module, discards its output, and imports its macros as a namespace:

```jinja
{% import 'forms.html' as forms %}
{{ forms.input('email') }}
```

The default context mode is `without context`:

```jinja
{% import 'macros.html' as macros with context %}
```

The context is a snapshot at import time. Later `{% set %}` assignments are not visible to the imported module.

### `from ... import`

Imports selected names from a template namespace:

```jinja
{% from 'forms.html' import input as form_input, label %}
{{ form_input('email') }}
```

The default context mode is `without context`; `with context` and `without context` are also supported.

### `macro`

Defines a callable template macro:

```jinja
{% macro input(name, value='') %}
  <input name="{{ name }}" value="{{ value }}">
{% endmacro %}

{{ input('email') }}
```

Macros support positional arguments, keyword arguments, and default parameter values.

- `varargs` receives additional positional arguments.
- `kwargs` receives additional keyword arguments.
- Introspection attributes include `name`, `arguments`, `catch_varargs`, `catch_kwargs`, and `caller`.

### `call` / `caller()`

Passes a block body to a macro as `caller()`:

```jinja
{% macro panel(title) %}
  <section>
    <h2>{{ title }}</h2>
    {{ caller() }}
  </section>
{% endmacro %}

{% call panel('Details') %}
  <p>Panel content</p>
{% endcall %}
```

The call block may declare parameters:

```jinja
{% call(item) list_panel() %}
  <li>{{ item }}</li>
{% endcall %}
```

The target macro must use `caller()` to receive the call block.

## Extension Tags

### `autoescape`

Overrides HTML escaping for the contents of a block:

```jinja
{% autoescape false %}{{ user_input }}{% endautoescape %}
{% autoescape true %}{{ user_input }}{% endautoescape %}
```

The state is restored after the block. `on` and `off` are also accepted as
aliases for `true` and `false`.

### `ifchanged`

Renders a body only when its expression value differs from the previous iteration:

```jinja
{% for item in items %}
  {% ifchanged item.category %}
    <h2>{{ item.category }}</h2>
  {% else %}
    <span>Category unchanged</span>
  {% endifchanged %}
  {{ item.name }}
{% endfor %}
```

Multiple values may be compared using commas:

```jinja
{% ifchanged item.category, item.status %}
```

Without expressions, `ifchanged` compares the rendered body:

```jinja
{% for item in items %}
  {% ifchanged %}{{ item.category }}{% endifchanged %}
{% endfor %}
```

This tag must be used inside a loop.

### `increment` / `decrement`

Outputs an independent named counter after incrementing or decrementing it:

```jinja
{% increment row %}
{% increment row %}
{% decrement row %}
```

The first `increment` outputs `0`; the first `decrement` outputs `-1`.

## Loaders and Custom Tags

Tags involving other templates—`extends`, `block`, `include`, `includes`, `import`, `from`, and `render`—require a loader.

- Missing templates are reported explicitly.
- Unknown or unclosed tags fail during compilation.
- Custom tags can be registered with `env.addTag(name, handler)`.
- Tags can be disabled with `env.banTag(name)`.
- `{% autoescape %}` and i18n tags are not currently implemented.
