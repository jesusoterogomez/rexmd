# Code fences

~~~
tilde fence
~~~

~~~python
print("tilde with language")
~~~

````markdown
```js
inner fence inside a four-backtick fence
```
````

`````
four backticks inside five: ````
`````

```js {highlight: [1, 3], title="example.js"}
const attributes = "info string with attributes";
```

```{.python .numberLines startFrom="10"}
print("pandoc-style attributes")
```

```no-such-language-xyz
unknown language falls back to plain
```

```
	tab-indented line
    four-space line
trailing spaces   
```

```c++
int main() { return 0; }
```

```diff
- removed
+ added
```

  ```
  fence indented two spaces
    keeps relative indent
  ```

```
```

``` sh
echo "space before language"
```

Inline triple ```backticks``` in text.

```sh
echo "this fence is never closed"

# the rest of the file is code

more text
