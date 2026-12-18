# Lists

A tight list:

- alpha
- bravo
- charlie

A loose list:

- delta

- echo

- foxtrot

Mixed nesting, ordered inside unordered inside ordered:

1. one
   - one dot a
     1. one dot a dot i
     2. one dot a dot ii
   - one dot b
2. two
   * two dot a
     + two dot a dot plus
3. three

An ordered list starting at 7, and one starting at 0:

7. seventh
8. eighth

0. zeroth
1. first

A list with a paragraph and an indented code block inside an item:

1. Item with paragraphs.

   Second paragraph of the item.

       indented code inside item
       second code line

2. Item with a fence:

   ```sh
   echo fenced inside item
   ```

- [ ] task open
- [x] task done
  - [ ] nested task
- not a task [ ] here

Lazy continuation in a list item
- lazy item first line
continued lazily without indent
- next item

A list right after a paragraph
* without a blank line
* still a list

10) parenthesis style
11) second paren

- a
 - b
  - c
   - d
    - e (a continuation of d, not code)
