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

## Before the beans reach you

The roast, start to finish. It is wider than the page: swipe sideways over it, or click it to open it full-pane and
zoom in.

```mermaid
flowchart LR
  green[Green beans] --> sort[Sort and weigh]
  sort --> charge[Charge the drum at 200 °C]
  charge --> dry[Drying, 4 to 5 min]
  dry --> yellow[Yellowing]
  yellow --> maillard[Maillard browning]
  maillard --> crack[First crack]
  crack --> develop[Development, 1 to 2 min]
  develop --> drop[Drop into the cooling tray]
  drop --> cool[Cool in 4 min]
  cool --> rest[Rest for 3 days]
  rest --> bag[Bag with a one-way valve]
```

Press `r` to see the diagrams' source; press it again to come back.
