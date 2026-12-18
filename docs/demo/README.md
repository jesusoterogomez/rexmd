# Brew Guide

A small handbook for making better coffee at home: recipes, gear and the numbers behind them.

- [Start here](#start-here)
- [The golden ratio](#the-golden-ratio)
- [Recipes](#recipes)
- [Morning checklist](#morning-checklist)
- [Further reading](#further-reading)

## Start here

Good coffee comes down to four things: **fresh beans**, the *right grind*, clean water and a ratio you can repeat.
Weigh everything. A cheap scale does more for your cup than an expensive grinder used by eye.

> [!TIP]
> Cmd-click any of the recipe links below: each one opens in its own pane, so this page stays where you left it.

## The golden ratio

Most brew methods land between 1:15 and 1:17, grams of coffee to grams of water.

| Method | Ratio | Grind | Time |
| --- | --- | --- | --- |
| Pour-over | 1:16 | Medium-fine | 3:00 |
| French press | 1:15 | Coarse | 4:00 |
| AeroPress | 1:14 | Fine | 1:45 |
| Cold brew | 1:8 | Extra coarse | 16 h |

A tiny helper to work out the water for any dose:

```python
def water_for(dose_g: float, ratio: float = 16.0) -> float:
    """Grams of water for `dose_g` grams of coffee at 1:`ratio`."""
    return round(dose_g * ratio, 1)

print(water_for(18))        # 288.0 g of water for an 18 g dose at 1:16, the usual starting point for a single mug of pour-over
```

## Recipes

1. [Pour-over](recipes/pour-over.md): bright and clean, the everyday cup.
2. [French press](recipes/french-press.md): heavy body, almost no technique.
3. [Cold brew](recipes/cold-brew.md): make it tonight, drink it all week.
4. [Brew flow](brew-flow.md): the whole pour-over as a diagram.

Not sure which to buy for? See the [gear notes](gear.md).

## Morning checklist

- [x] Fill the kettle with filtered water
- [x] Weigh 18 g of beans
- [ ] Grind just before brewing
- [ ] Rinse the paper filter
- [ ] Start the timer with the first pour

## Further reading

- [Coffee preparation](https://en.wikipedia.org/wiki/Coffee_preparation) on Wikipedia
- [Brewing ratios explained](https://en.wikipedia.org/wiki/Coffee#Brewing)

---

*Last updated after a very good Ethiopian natural.*
