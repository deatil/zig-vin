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
# 标题
## title = {{ str }}

这是 **粗体** 文本。
{% endmd %}
~~~

set data example:
~~~zig
const content =
    \\# 标题
    \\## title
    \\
    \\这是 **粗体** 文本。
    ;
~~~

~~~html
{% md content %}
~~~
