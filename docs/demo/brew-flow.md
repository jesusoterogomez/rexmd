# Brew flow

How a pour-over comes together, from beans to cup. [Back to the guide](README.md)

```mermaid
flowchart TD
  beans[Weigh 18 g of beans] --> grind[Grind medium-fine]
  water[Heat 300 g of water to 94 °C] --> bloom
  grind --> bloom[Bloom with 40 g, wait 30 s]
  bloom --> pour[Pour the rest in slow circles]
  pour --> taste{Tastes right?}
  taste -- Yes --> cup[Enjoy]
  taste -- Sour --> finer[Grind finer next time]
  taste -- Bitter --> coarser[Grind coarser next time]
```

Press `r` to see the diagram's source; press it again to come back.
