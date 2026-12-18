# Images

A relative image:

![corners](../corners.png)

A remote image, never fetched:

![remote badge](https://img.shields.io/badge/build-passing-green.svg)

A missing image:

![missing picture](does-not-exist.png)

An SVG:

![vector](compat-image.svg)

A data URL:

![data](data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==)

An image with an empty alt and a title:

![](../pixel.png "Title")

A row of badges:

[![one](https://example.com/1.svg)](https://example.com) [![two](https://example.com/2.svg)](https://example.com) ![three](../pixel.png)

An image with a reference: ![ref image][pic]

[pic]: ../tall.png

An image link to a missing file inside text: see ![alt](nothing.png) here.
