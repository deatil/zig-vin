## Zmd tag

Use markdown:
https://github.com/jetzig-framework/zmd

Get zmd pkg:
~~~sh
zig fetch --save=zmd git+https://github.com/jetzig-framework/zmd#main
~~~

~~~zig
const vin_zmd = @import("vin_zmd.zig");

try env.addTag("md", vin_zmd.tagMd);
~~~

example:
~~~html
{% md %}
# Title
## title = {{ str }}

This is **bold** text.
{% endmd %}
~~~

set data example:
~~~zig
const content =
    \\# Title
    \\## title
    \\
    \\This is **bold** text.
    ;
~~~

~~~html
{% md content %}
~~~
