-- =====================================================================
--  Attention in the newsvendor problem — ready-made queries
--  Run in Supabase → SQL Editor. Replace 'PILOT1' with your study code.
--  (The SQL Editor runs as the database owner, so it sees every study.)
-- =====================================================================

-- 1. Sample: joined / finished per arm
select arm, count(*) joined, count(finished_at) finished,
       round(avg(extract(epoch from finished_at - created_at)) / 60, 1) as minutes
from v_mnv_participants where study_code = 'PILOT1' group by arm;

-- 2. Pull-to-centre by arm (finished participants)
select arm, min(qstar) qstar, round(avg(mean_order), 1) mean_order, round(avg(mean_ptc), 3) mean_ptc,
       round(stddev(mean_ptc), 3) sd_ptc, count(*) n
from v_mnv_participants where study_code = 'PILOT1' and finished_at is not null group by arm;

-- 3. Where attention goes: share of box-open time per box, by arm
select arm,
       round(100.0 * sum(dwell_price)   / sum(dwell_total), 1) pct_price,
       round(100.0 * sum(dwell_cost)    / sum(dwell_total), 1) pct_cost,
       round(100.0 * sum(dwell_salvage) / sum(dwell_total), 1) pct_salvage,
       round(100.0 * sum(dwell_mean)    / sum(dwell_total), 1) pct_mean,
       round(100.0 * sum(dwell_range)   / sum(dwell_total), 1) pct_range,
       round(100.0 * sum(dwell_history) / sum(dwell_total), 1) pct_history,
       round(avg((opens_cost    > 0)::int), 3) frac_rounds_cost_opened,
       round(avg((opens_salvage > 0)::int), 3) frac_rounds_salvage_opened,
       round(avg((opens_mean    > 0)::int), 3) frac_rounds_mean_opened
from v_mnv_decisions where study_code = 'PILOT1' group by arm;

-- 4. The key test (between participants): does attention to cost + salvage
--    go with less pull-to-centre? Correlation per arm.
select arm, count(*) n,
       round(corr(share_cost_salvage, mean_ptc)::numeric, 3) r_share_costsalv_ptc,
       round(corr(frac_rounds_cost_opened, mean_ptc)::numeric, 3) r_cost_opened_ptc
from v_mnv_participants where study_code = 'PILOT1' and finished_at is not null group by arm;

-- 5. Within participants: rounds where cost or salvage was opened vs not
select arm, (opens_cost + opens_salvage > 0) as looked_at_cost_or_salvage,
       count(*) rounds, round(avg(ptc), 3) mean_ptc, round(avg(abs(order_qty - qstar)), 1) mean_abs_dev
from v_mnv_decisions where study_code = 'PILOT1' group by 1, 2 order by 1, 2;

-- 6. Attention over time (first vs last 10 rounds)
select arm, case when round <= 10 then 'rounds 1-10' when round > 20 then 'rounds 21-30' else 'rounds 11-20' end as block,
       round(avg(dwell_total) / 1000.0, 2) secs_in_boxes, round(avg(share_cost_salvage), 3) share_cost_salvage,
       round(avg(ptc), 3) mean_ptc
from v_mnv_decisions where study_code = 'PILOT1' group by 1, 2 order by 1, 2;

-- 7. Demand chasing (Schweitzer & Cachon 2000): slope of the order change on last round's (demand − order)
select arm, round(regr_slope(order_change, last_demand_minus_order)::numeric, 3) slope, count(*) n
from v_mnv_decisions where study_code = 'PILOT1' and order_change is not null group by arm;

-- 8. Acquisition order: which box is opened first in a round
select arm, first_box, count(*) rounds
from v_mnv_decisions where study_code = 'PILOT1' and first_box is not null group by 1, 2 order by 1, 3 desc;

-- 9. Position check: does grid position drive attention? (should be flat if order randomisation works)
select position, count(*) opens, round(avg(dwell_ms)) mean_dwell_ms
from v_mnv_events where study_code = 'PILOT1' group by position order by position;

-- 10. Data quality: short openings (< 200 ms are usually passes, not reads), tab switches, quiz errors
select p.arm, p.prolific_pid, p.lab_id, p.quiz_errors, p.blur_ms, p.mean_decision_ms,
       (select count(*) from v_mnv_events e where e.participant_id = p.participant_id and e.dwell_ms < 200) short_opens,
       (select count(*) from v_mnv_events e where e.participant_id = p.participant_id) all_opens
from v_mnv_participants p where study_code = 'PILOT1' order by p.blur_ms desc nulls last;

-- 11. Bonus file for Prolific (Submissions → Bulk bonus payment: "participant_id,amount")
select prolific_pid || ',' || to_char(bonus, 'FM990.00') as line
from v_mnv_participants where study_code = 'PILOT1' and finished_at is not null and bonus > 0 and prolific_pid is not null;

-- Remove a test participant (e.g. yourself) and all their rows:
-- delete from mnv_participants where lab_id = 'test' and study_id = (select id from mnv_studies where code = 'PILOT1');
