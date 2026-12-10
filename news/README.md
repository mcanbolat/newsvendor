# Attention in the newsvendor problem (Mouselab study)

A between-subjects web experiment that tests whether pull-to-centre comes from **not looking at cost and salvage
value** and focusing on mean demand. It measures attention without an eye tracker using the **Mouselab** method
(Payne, Bettman & Johnson, 1988; web version MouselabWEB, Willemsen & Johnson, 2011): selling price, unit cost and
salvage value are hidden in boxes and show only while the mouse is over them; demand information is always shown. The page logs each opening with its open and close time.

It uses the same free stack and Supabase project as the game in the folder above:

| Piece | Where it runs |
|---|---|
| `index.html`: the participant study | GitHub Pages (`…github.io/newsvendor/news/`) |
| `admin.html`: researcher dashboard and CSV exports | GitHub Pages, behind your Supabase login |
| `news_schema.sql`: tables, study logic, views, row-level security | Supabase, **same project** (objects prefixed `mnv_`) |
| `news_analysis.sql`: ready-made queries | Supabase SQL Editor |

**Try it first, without setup:** `news/?demo=1` (add `&arm=low` or `&arm=high`, and `&rounds=3` for a quick run)
and `news/admin.html?demo=1` (simulated data). Nothing is saved in demo mode.

---

## Design

- **Arms (between subjects, balanced random assignment on the server):**
  critical ratio CR = (p − c)/(p − s) of **0.25** or **0.75**. Only the unit cost differs between arms.
- **Demand distribution (per study):** uniform, normal (mean and standard deviation, truncated to the range) or
  triangular (most likely value). Demand is always a whole number between the study's min and max. The *Demand range*
  panel shows the range plus a short description of the spread (for example "bell-shaped, standard deviation 30"), and
  *Average demand* shows the distribution's mean. The database computes Q\* and the mean exactly for the rounded
  distribution, and draws the demand sequence from it.
- **30 rounds**, feedback after each round (demand, units sold, left over, unmet demand, profit, running total).
- **Always shown:** Average demand · Demand range · Past rounds (last 4 results), in a row above the boxes.
- **Three hidden boxes** in one row: Selling price · Unit cost · Salvage value. Their order is shuffled once per
  participant and stays fixed for all 30 rounds, so position effects average out (check with query 9). Only these
  three are logged; `dwell_/opens_` mean, range and history are 0 for rounds played with this layout.
- A value is written into the page **only while its box is open**, so it can't be found by searching or selecting text.
- Only one box can be open at a time. A box closes when the mouse leaves it, when the window loses focus, or when the
  order is placed.
- **Instructions** explain the task and the profit formula in words, with **no numbers**, then a 3-box practice
  grid (the participant must open all three), then a 4-question comprehension check (errors are counted).
- **End questionnaire:** self-rated importance (1–7) of each of the six pieces of information, a free-text strategy,
  and whether they used a calculator or paper. This lets you compare stated with measured attention.
- **Prolific:** the link carries `PROLIFIC_PID`, `STUDY_ID` and `SESSION_ID`. The same PID coming back resumes where
  they left off (no second assignment). At the end, *Finish* sends them to your completion URL.
- **Lab:** without a Prolific ID the page asks for a participant ID. The same ID resumes.
- **Control condition (per study):** tick *Control condition: show price, cost and salvage openly* when creating a
  study, and all six pieces of information are shown as plain panels with no hidden boxes. The instructions, quiz and
  everything else stay the same; decision time and focus loss are still recorded, and no box openings are logged.
  `params_visible` in the Decisions and Participants CSVs marks these rows. Run it as its own study code, or in parallel
  with the hidden-box study, so both draw from the same platform and population.
- **Order box:** only digits can be typed, and nothing above the top of the range.
- **Phones and tablets are blocked** (Mouselab needs hover). Set the device requirement to *Desktop* in Prolific too.

### Parameter values: these are assumptions, change them per study in the dashboard

| | CR 0.75 arm | CR 0.25 arm |
|---|---|---|
| Selling price p | 20 | 20 |
| Salvage value s | 4 | 4 |
| Unit cost c | 8 | 16 |
| Demand | uniform on 0…200 (mean 100); normal or triangular can be chosen per study | same |
| Q\* | 150 | 50 |
| Expected profit per round at Q\* | $900 | $100 |

A **positive salvage value** is deliberate: with s = 0 the salvage box carries no information, and attention to it
could not matter. The demand sequence is drawn once per study, so both arms face the same demand.

### Payment

Fixed participation fee (set in Prolific) plus a profit bonus, as in Schweitzer & Cachon (2000) and Bolton &
Katok (2008). Prices, costs and profit are shown to participants in game dollars ($). Game profit converts to the real bonus at a **different rate per arm** (defaults $0.075 and $0.65 per $1,000 of game profit) so
that playing Q\* earns about $2 in either arm. The bonus is floored at $0 and capped ($3 by default). Set both rates
to 0 for a flat fee only: the bonus text then disappears. The dashboard shows the expected bonus at Q\* and at mean
demand while you set parameters. Note that the newsvendor payoff is flat near Q\*, so the bonus difference between
Q\* and mean demand is small in the CR 0.75 arm. Pay bonuses with **Prolific bonus CSV** in the dashboard
(Prolific → Submissions → Bulk bonus payment).

---

## Setup (once)

1. **Database:** Supabase → SQL Editor → New query → paste all of `news_schema.sql` → Run (also after updates; it upgrades in place). It only adds `mnv_*`
   objects and doesn't touch the newsvendor or FSA tables. It is safe to run again.
2. **Login:** use your existing researcher login from the newsvendor game.
3. **Website:** already on GitHub Pages with this repository. `news/` uses `../config.js`.

## Running a study

1. Open `news/admin.html`, log in, and create a study (for example code `PILOT1`). Check Q\* and the expected bonus in the preview.
2. Do one run yourself with the lab link and ID `test`, then delete it (last line of `news_analysis.sql`).
3. In Prolific, paste the **Prolific study URL** from the dashboard and choose *URL parameters*. Put your
   completion code into the study's completion URL in the dashboard (the `cc=` part).
4. Watch the dashboard. **Close study** when you have enough participants.
5. Export **Decisions CSV** (one row per round, with dwell time and number of openings per box, PTC, Q\*),
   **Box events CSV** (one row per opening: box, grid position, open/close ms, dwell) and **Participants CSV**.

## Measures

- `ptc` = (order − Q\*) / (mean demand − Q\*): 0 = Q\*, 1 = mean demand.
- `dwell_<box>`, `opens_<box>`: ms and number of openings per box in each round. `first_box`: first box opened.
- `share_cost_salvage`: share of box-open time on cost + salvage (out of price + cost + salvage with the 3-box layout).
  `share_demand` is 0 with the 3-box layout, since demand information is always visible.
- `decision_ms`: round start → order. `blur_ms`, `blur_n`: time and number of times the window lost focus.
- Short openings (under ~200 ms) are usually the mouse passing over a box. Filter them in analysis with the events file.

## Data model

- `mnv_studies`: parameters, demand sequence, payment, completion URL, open/closed, owner.
- `mnv_participants`: arm, unit cost, box order, Prolific IDs or lab ID, intro time, quiz errors, questionnaire, total profit, bonus.
- `mnv_decisions`: one row per round with outcome and per-box attention totals.
- `mnv_events`: one row per box opening.
- Views: `v_mnv_decisions`, `v_mnv_participants`, `v_mnv_events`.

Participants can only call five functions (`mnv_join`, `mnv_resume`, `mnv_intro_done`, `mnv_submit`, `mnv_survey`).
They cannot read or write any table directly, and demand stays on the server until after they order.
Row-level security limits the dashboard to studies you own.

**Ethics:** the first screen has a short placeholder consent text. Replace it with your IRB-approved consent
(in `index.html`, the first entry of `pages()`).

### References
- Payne, J. W., Bettman, J. R., & Johnson, E. J. (1988). Adaptive strategy selection in decision making. *JEP: LMC*, 14(3), 534–552.
- Willemsen, M. C., & Johnson, E. J. (2011). Visiting the decision factory: Observing cognition with MouselabWEB and other information acquisition methods. In *A Handbook of Process Tracing Methods for Decision Research*.
- Schweitzer, M. E., & Cachon, G. P. (2000). Decision bias in the newsvendor problem with a known demand distribution. *Management Science*, 46(3), 404–420.
- Bolton, G. E., & Katok, E. (2008). Learning by doing in the newsvendor problem. *M&SOM*, 10(3), 519–538.
