---
title: Sample document
author: rexmd
---

# Sample document

A paragraph with *emphasis*, **strong text**, ~~strikethrough~~, `inline code` and a [link](https://example.com). It also cites a footnote.[^note]

## Lists

1. First ordered item
2. Second ordered item

* An unordered item
* Another unordered item

- [x] A finished task
- [ ] An open task

### Quotes and alerts

> A plain block quote.

> [!NOTE]
> Useful information the reader should know.

> [!WARNING]
> Critical content that needs the reader's attention.

## Code

```swift
struct Greeting {
  let text = "Hello"
}
```

## Table

| Left | Center | Right |
| :--- | :----: | ----: |
| a    | b      | c     |
| 1    | 2      | 3     |

---

![corners](corners.png)

[^note]: The footnote text.

## More constructs

A long paragraph that wraps across several lines of the content column, so the line height, the measure and the space between wrapped lines can be judged at a glance. It also cites a second footnote.[^second] Press <kbd>Ctrl</kbd> + <kbd>C</kbd> to copy,<br>then carry on reading.

Run `git push --y` and `typeof jq` before the release.[^note]
Open the palette with <kbd>Cmd</kbd><kbd>Shift</kbd><kbd>P</kbd>,<br>
then pick a command; \<br> and &lt;kbd&gt; stay as written.

- Level one bullet
  - Level two bullet
    1. Level three number
    2. Another level three number
  - Another level two bullet
    - Level three bullet
- Back at level one

An indented code block follows.

    indented code block
    second line of indented code

<div align="center">
  <b>An HTML block</b>
</div>

> [!TIP]
> A helpful suggestion.

> [!IMPORTANT]
> Key information the reader needs.

> [!CAUTION]
> Negative consequences of an action.

| Name | Example |
| ---- | ------- |
| Code | `let x = 1` and a [link](https://example.com) |
| Descenders | `gjpqy` and <kbd>g</kbd> |
| Wrapped | `git pull --rebase` `npm run build` `yarn add -D typescript` `go test ./...` `cargo build --release` `swift test --parallel` <kbd>Cmd</kbd> <kbd>Q</kbd> |

[^second]: The second footnote, with a little more text.
