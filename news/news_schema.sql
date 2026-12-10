-- =====================================================================
--  Attention in the newsvendor problem (Mouselab) — database schema
--  Supabase / Postgres. Lives in the same project as the newsvendor game
--  and the FSA simulation; every object here is prefixed mnv_.
--
--  Run this whole file once in Supabase → SQL Editor → New query → Run.
--  It is safe to run again.
--
--  Design
--   * Between subjects: critical ratio 0.25 (high unit cost) or 0.75 (low
--     unit cost). Price, salvage value and demand are the same in both arms.
--     Arms are filled by balanced randomisation on the server.
--   * Process tracing with hidden information boxes (Mouselab / MouselabWEB,
--     Payne, Bettman & Johnson 1988; Willemsen & Johnson 2011). Three hidden
--     boxes: price, cost, salvage. The participant sees a value only while
--     the mouse is over its box. Every opening is logged with open and close
--     times (ms from the start of the round). Average demand, demand range
--     and past rounds are always shown (the mean/range/history columns stay
--     for older data and are 0 for new rounds).
--   * Demand is uniform, truncated normal or triangular (chosen per study),
--     always whole units within [demand_min, demand_max].
--   * Hidden-box positions are shuffled once per participant on the server and
--     stay fixed for all rounds.
--   * The demand sequence is drawn once per study when it is created, so
--     both arms face the same demand. It stays on the server.
--   * Participants never touch tables; they call the mnv_ functions below.
--     The researcher logs in (Supabase Auth, the same login as the other
--     games) and, through row-level security, sees only their own studies.
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------------------------------------------------------------------
--  Tables
-- ---------------------------------------------------------------------
create table if not exists public.mnv_studies (
  id               uuid primary key default gen_random_uuid(),
  code             text not null unique check (code ~ '^[A-Z0-9]{3,16}$'),
  title            text not null default 'Attention in the newsvendor problem',
  -- ASSUMED defaults: p = 20, s = 4, U{0..200}. CR = (p − c)/(p − s):
  --   c = 8  → CR 0.75, Q* = 150      c = 16 → CR 0.25, Q* = 50
  price            int  not null default 20 check (price > 0),
  salvage          int  not null default 4  check (salvage >= 0),
  cost_high_cr     int  not null default 8,      -- arm 'high' (CR 0.75)
  cost_low_cr      int  not null default 16,     -- arm 'low'  (CR 0.25)
  demand_min       int  not null default 0 check (demand_min >= 0),
  demand_max       int  not null default 200,
  n_rounds         int  not null default 30 check (n_rounds between 1 and 100),
  demand           int[],                         -- drawn on insert if left empty
  arm_mode         text not null default 'random' check (arm_mode in ('random','low','high')),
  -- Bonus: total points × rate / 1000 dollars, floored at 0 and capped.
  -- ASSUMED rates make the bonus for optimal play about equal across arms
  -- (expected optimal profit per round is 900 points at CR 0.75 and 100 at CR 0.25).
  bonus_per_1000_high numeric not null default 0.075 check (bonus_per_1000_high >= 0),
  bonus_per_1000_low  numeric not null default 0.65  check (bonus_per_1000_low  >= 0),
  bonus_cap        numeric not null default 3.00 check (bonus_cap >= 0),
  completion_url   text not null default 'https://app.prolific.com/submissions/complete?cc=XXXXXXX',
  require_hover    boolean not null default true,  -- block touch-only devices
  is_open          boolean not null default true,
  owner            uuid not null default auth.uid() references auth.users(id) on delete cascade,
  created_at       timestamptz not null default now(),
  check (salvage < cost_high_cr and cost_high_cr < price),
  check (salvage < cost_low_cr  and cost_low_cr  < price),
  check (demand_max > demand_min)
);

-- Demand distribution (added after the first release; safe on existing installs).
--   uniform:    every whole number demand_min..demand_max equally likely
--   normal:     N(demand_mean, demand_sd²) truncated to [demand_min, demand_max], rounded to whole units
--   triangular: min demand_min, most likely demand_mode, max demand_max, rounded to whole units
alter table public.mnv_studies add column if not exists dist text not null default 'uniform';
alter table public.mnv_studies add column if not exists demand_mean numeric;
alter table public.mnv_studies add column if not exists demand_sd   numeric;
alter table public.mnv_studies add column if not exists demand_mode numeric;
-- filled in by the trigger below from the distribution
alter table public.mnv_studies add column if not exists mean_demand numeric;
alter table public.mnv_studies add column if not exists qstar_high  int;
alter table public.mnv_studies add column if not exists qstar_low   int;
-- Control condition: price, cost and salvage shown openly (no hidden boxes). Decision
-- time and focus loss are still recorded; no box openings are logged.
alter table public.mnv_studies add column if not exists show_params boolean not null default false;

create table if not exists public.mnv_participants (
  id                  uuid primary key default gen_random_uuid(),
  token               uuid not null default gen_random_uuid(),   -- secret kept in the browser
  study_id            uuid not null references public.mnv_studies(id) on delete cascade,
  arm                 text not null check (arm in ('low','high')),
  unit_cost           int  not null,
  box_order           text[] not null,                           -- grid positions, left→right, top→bottom
  prolific_pid        text check (char_length(prolific_pid) <= 64),
  prolific_study_id   text check (char_length(prolific_study_id) <= 64),
  prolific_session_id text check (char_length(prolific_session_id) <= 64),
  lab_id              text check (char_length(lab_id) <= 64),
  user_agent          text,
  screen              text,
  intro_ms            int,
  quiz_errors         int,
  survey              jsonb,
  total_profit        int,
  bonus               numeric,
  created_at          timestamptz not null default now(),
  finished_at         timestamptz
);
create unique index if not exists mnv_participants_pid_uq
  on public.mnv_participants (study_id, prolific_pid) where prolific_pid is not null;
create unique index if not exists mnv_participants_lab_uq
  on public.mnv_participants (study_id, lab_id) where lab_id is not null;

create table if not exists public.mnv_decisions (
  id              bigint generated always as identity primary key,
  participant_id  uuid not null references public.mnv_participants(id) on delete cascade,
  round           int  not null,
  order_qty       int  not null,
  demand          int  not null,
  sales           int  not null,
  leftover        int  not null,
  shortage        int  not null,
  profit          int  not null,
  decision_ms     int,             -- round start → submit
  blur_ms         int,             -- time the window was hidden or unfocused during the round
  blur_n          int,
  n_opens         int  not null default 0,
  -- dwell (ms) and number of openings per box in this round
  dwell_price int not null default 0, dwell_cost int not null default 0, dwell_salvage int not null default 0,
  dwell_mean  int not null default 0, dwell_range int not null default 0, dwell_history int not null default 0,
  opens_price int not null default 0, opens_cost int not null default 0, opens_salvage int not null default 0,
  opens_mean  int not null default 0, opens_range int not null default 0, opens_history int not null default 0,
  first_box       text,            -- first box opened this round
  created_at      timestamptz not null default now(),
  unique (participant_id, round)
);

create table if not exists public.mnv_events (
  id              bigint generated always as identity primary key,
  participant_id  uuid not null references public.mnv_participants(id) on delete cascade,
  round           int  not null,
  seq             int  not null,   -- 1, 2, … within the round
  box             text not null check (box in ('price','cost','salvage','mean','range','history')),
  position        int  not null,   -- 1..6 grid cell where the box was shown
  t_open_ms       int  not null,
  t_close_ms      int  not null,
  dwell_ms        int generated always as (t_close_ms - t_open_ms) stored,
  device          text,            -- pointer type: mouse / pen / touch
  unique (participant_id, round, seq)
);
create index if not exists mnv_events_part_idx on public.mnv_events (participant_id, round);

-- ---------------------------------------------------------------------
--  Helpers
-- ---------------------------------------------------------------------
create or replace function public.mnv_cr(s public.mnv_studies, p_arm text)
returns numeric language sql immutable set search_path = public as $$
  select (s.price - case when p_arm = 'high' then s.cost_high_cr else s.cost_low_cr end)::numeric
         / (s.price - s.salvage)
$$;

-- Standard normal CDF (Abramowitz & Stegun 7.1.26, error < 1.5e-7)
create or replace function public.mnv_phi(x numeric)
returns numeric language sql immutable set search_path = public as $$
  select case when x >= 0 then 1 - 0.5 * e else 0.5 * e end
  from (select t * exp(-z * z) * (0.254829592 + t * (-0.284496736 + t * (1.421413741 + t * (-1.453152027 + t * 1.061405429)))) e
          from (select least(abs(x), 10) / sqrt(2) z, 1 / (1 + 0.3275911 * least(abs(x), 10) / sqrt(2)) t) a) b
$$;

-- P(D ≤ q) for whole-number demand q under the study's distribution
create or replace function public.mnv_cdf(s public.mnv_studies, q numeric)
returns numeric language sql immutable set search_path = public as $$
  select least(1, greatest(0, case s.dist
    when 'uniform' then (q - s.demand_min + 1) / (s.demand_max - s.demand_min + 1)
    when 'normal'  then (mnv_phi((q + 0.5 - s.demand_mean) / s.demand_sd) - mnv_phi((s.demand_min - 0.5 - s.demand_mean) / s.demand_sd))
                      / nullif(mnv_phi((s.demand_max + 0.5 - s.demand_mean) / s.demand_sd) - mnv_phi((s.demand_min - 0.5 - s.demand_mean) / s.demand_sd), 0)
    when 'triangular' then (select case when x <= s.demand_min then 0 when x >= s.demand_max then 1
                                        when x <= s.demand_mode then (x - s.demand_min) ^ 2 / ((s.demand_max - s.demand_min) * (s.demand_mode - s.demand_min))
                                        else 1 - (s.demand_max - x) ^ 2 / ((s.demand_max - s.demand_min) * (s.demand_max - s.demand_mode)) end
                              from (select q + 0.5 x) z)
  end))
$$;

-- Q*: smallest whole number Q with P(D ≤ Q) ≥ CR (stored on the study)
create or replace function public._mnv_qstar_calc(s public.mnv_studies, p_arm text)
returns int language sql immutable set search_path = public as $$
  select min(q) from generate_series(s.demand_min, s.demand_max) q where mnv_cdf(s, q) >= mnv_cr(s, p_arm) - 1e-9
$$;
create or replace function public._mnv_mean_calc(s public.mnv_studies)
returns numeric language sql immutable set search_path = public as $$
  select round(sum(k * (mnv_cdf(s, k) - mnv_cdf(s, k - 1))), 2) from generate_series(s.demand_min, s.demand_max) k
$$;
create or replace function public.mnv_qstar(s public.mnv_studies, p_arm text)
returns int language sql immutable set search_path = public as $$
  select case when p_arm = 'high' then s.qstar_high else s.qstar_low end
$$;

-- Check the distribution, fill in mean and Q*, and draw the demand sequence
create or replace function public._mnv_prepare(s inout public.mnv_studies)
language plpgsql set search_path = public as $$
begin
  if s.dist not in ('uniform','normal','triangular') then raise exception 'Unknown distribution %', s.dist; end if;
  if s.dist = 'normal' and (s.demand_mean is null or s.demand_sd is null or s.demand_sd <= 0) then
    raise exception 'Normal demand needs a mean and a standard deviation above 0';
  end if;
  if s.dist = 'triangular' and (s.demand_mode is null or s.demand_mode < s.demand_min or s.demand_mode > s.demand_max) then
    raise exception 'Triangular demand needs a most likely value between the minimum and the maximum';
  end if;
  if s.dist = 'uniform' then s.demand_mean := null; s.demand_sd := null; s.demand_mode := null; end if;
  if s.dist = 'normal' then s.demand_mode := null; end if;
  if s.dist = 'triangular' then s.demand_mean := null; s.demand_sd := null; end if;
  s.mean_demand := _mnv_mean_calc(s);
  s.qstar_high  := _mnv_qstar_calc(s, 'high');
  s.qstar_low   := _mnv_qstar_calc(s, 'low');
end $$;

create or replace function public._mnv_draw_demand()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  new := _mnv_prepare(new);
  if new.demand is null or cardinality(new.demand) = 0 then
    -- inverse-CDF draw on the whole numbers in the range
    select array_agg((select min(k) from generate_series(new.demand_min, new.demand_max) k
                       where mnv_cdf(new, k) >= x.u) order by x.r)
      into new.demand
      from (select r, random() u from generate_series(1, new.n_rounds) r) x;
  end if;
  new.n_rounds := cardinality(new.demand);
  if exists (select 1 from unnest(new.demand) d where d < new.demand_min or d > new.demand_max or d is null) then
    raise exception 'Every demand value must lie between demand_min and demand_max';
  end if;
  return new;
end $$;

drop trigger if exists mnv_studies_draw_trg on public.mnv_studies;
create trigger mnv_studies_draw_trg
  before insert on public.mnv_studies
  for each row execute function public._mnv_draw_demand();

-- Parameters are locked once anyone has joined; before that, mean and Q* follow edits
create or replace function public._mnv_lock_params()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from mnv_participants where study_id = old.id) and
     (new.price, new.salvage, new.cost_high_cr, new.cost_low_cr, new.demand_min, new.demand_max,
      new.demand, new.arm_mode, new.bonus_per_1000_high, new.bonus_per_1000_low, new.bonus_cap,
      new.dist, new.demand_mean, new.demand_sd, new.demand_mode, new.show_params)
     is distinct from
     (old.price, old.salvage, old.cost_high_cr, old.cost_low_cr, old.demand_min, old.demand_max,
      old.demand, old.arm_mode, old.bonus_per_1000_high, old.bonus_per_1000_low, old.bonus_cap,
      old.dist, old.demand_mean, old.demand_sd, old.demand_mode, old.show_params) then
    raise exception 'Settings are locked once participants have joined. Create a new study instead.';
  end if;
  new := _mnv_prepare(new);
  return new;
end $$;

drop trigger if exists mnv_studies_lock_trg on public.mnv_studies;
create trigger mnv_studies_lock_trg
  before update on public.mnv_studies
  for each row execute function public._mnv_lock_params();

-- ---------------------------------------------------------------------
--  Participant-facing functions (callable with the public/anon key)
-- ---------------------------------------------------------------------
create or replace function public._mnv_state(p_id uuid)
returns json language sql stable security definer set search_path = public as $$
  select json_build_object(
    'participant_id', p.id,
    'token',          p.token,
    'study_code',     s.code,
    'arm',            p.arm,
    'n_rounds',       s.n_rounds,
    'price',          s.price,
    'unit_cost',      p.unit_cost,
    'salvage',        s.salvage,
    'demand_min',     s.demand_min,
    'demand_max',     s.demand_max,
    'mean_demand',    s.mean_demand,
    'dist',           s.dist,
    'demand_sd',      s.demand_sd,
    'demand_mode',    s.demand_mode,
    'box_order',      p.box_order,
    'bonus_per_1000', case when p.arm = 'high' then s.bonus_per_1000_high else s.bonus_per_1000_low end,
    'bonus_cap',      s.bonus_cap,
    'require_hover',  s.require_hover,
    'show_params',    s.show_params,
    'is_open',        s.is_open,
    'intro_done',     p.intro_ms is not null,
    'survey_done',    p.survey is not null,
    'finished',       p.finished_at is not null,
    'total_profit',   p.total_profit,
    'bonus',          p.bonus,
    'completion_url', case when p.finished_at is not null then s.completion_url end,
    'history', coalesce((
        select json_agg(json_build_object(
                 'round', d.round, 'order_qty', d.order_qty, 'demand', d.demand, 'sales', d.sales,
                 'leftover', d.leftover, 'shortage', d.shortage, 'profit', d.profit)
               order by d.round)
        from mnv_decisions d where d.participant_id = p.id), '[]'::json)
  )
  from mnv_participants p join mnv_studies s on s.id = p.study_id
  where p.id = p_id
$$;

create or replace function public.mnv_join(
  p_code text, p_prolific_pid text default null, p_prolific_study text default null,
  p_prolific_session text default null, p_lab_id text default null,
  p_user_agent text default null, p_screen text default null)
returns json language plpgsql security definer set search_path = public as $$
declare
  s    mnv_studies;
  pick text;
  pid  uuid;
begin
  select * into s from mnv_studies where code = upper(trim(p_code));
  if not found then raise exception 'Study code not found'; end if;

  p_prolific_pid := nullif(trim(p_prolific_pid), '');
  p_lab_id       := nullif(trim(p_lab_id), '');
  if p_prolific_pid is null and p_lab_id is null then
    raise exception 'Please enter your participant ID';
  end if;

  -- the same person coming back resumes where they left off
  select id into pid from mnv_participants
   where study_id = s.id and (prolific_pid = p_prolific_pid or lab_id = p_lab_id);
  if found then return _mnv_state(pid); end if;

  if not s.is_open then raise exception 'This study is closed'; end if;

  -- serialise joins to this study so the balancing counts are exact
  perform 1 from mnv_studies where id = s.id for update;

  if s.arm_mode = 'random' then
    select a into pick
      from unnest(array['low','high']) a
      left join lateral (select count(*) n from mnv_participants
                          where study_id = s.id and arm = a) k on true
     order by k.n, random()
     limit 1;
  else
    pick := s.arm_mode;
  end if;

  insert into mnv_participants (study_id, arm, unit_cost, box_order, prolific_pid, prolific_study_id,
                                prolific_session_id, lab_id, user_agent, screen)
  values (s.id, pick,
          case when pick = 'high' then s.cost_high_cr else s.cost_low_cr end,
          (select array_agg(b order by random())
             from unnest(array['price','cost','salvage']) b),
          p_prolific_pid, left(nullif(trim(p_prolific_study), ''), 64),
          left(nullif(trim(p_prolific_session), ''), 64), p_lab_id,
          left(p_user_agent, 300), left(p_screen, 40))
  returning id into pid;

  return _mnv_state(pid);
end $$;

create or replace function public.mnv_resume(p_participant uuid, p_token uuid)
returns json language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from mnv_participants where id = p_participant and token = p_token) then
    raise exception 'Saved session not found';
  end if;
  return _mnv_state(p_participant);
end $$;

-- Called once when the participant passes the comprehension quiz
create or replace function public.mnv_intro_done(p_participant uuid, p_token uuid, p_ms int, p_quiz_errors int)
returns void language plpgsql security definer set search_path = public as $$
begin
  update mnv_participants
     set intro_ms    = coalesce(intro_ms, least(greatest(p_ms, 0), 7200000)),
         quiz_errors = coalesce(quiz_errors, least(greatest(p_quiz_errors, 0), 1000))
   where id = p_participant and token = p_token;
end $$;

-- One decision. p_events is a JSON array of box openings in this round:
--   [{"box":"cost","pos":3,"t0":1234,"t1":1890,"dev":"mouse"}, …]
create or replace function public.mnv_submit(
  p_participant uuid, p_token uuid, p_round int, p_order int,
  p_decision_ms int default null, p_events jsonb default '[]',
  p_blur_ms int default null, p_blur_n int default null)
returns json language plpgsql security definer set search_path = public as $$
declare
  p     mnv_participants;
  s     mnv_studies;
  done  int;
  d     int;
  pr    int;
  ev    record;
  n     int := 0;
  dw    jsonb := '{}';
  op    jsonb := '{}';
  first text;
  tot   int;
  bon   numeric;
begin
  select * into p from mnv_participants where id = p_participant and token = p_token for update;
  if not found then raise exception 'Saved session not found'; end if;
  if p.intro_ms is null then raise exception 'Please finish the instructions first'; end if;
  select * into s from mnv_studies where id = p.study_id;

  select count(*) into done from mnv_decisions where participant_id = p.id;
  if p_round <> done + 1 then
    -- a repeated submit (e.g. a double click or a retry after a network error)
    if p_round <= done then return _mnv_state(p.id); end if;
    raise exception 'Unexpected round';
  end if;
  if p_round > s.n_rounds then raise exception 'All rounds are finished'; end if;
  if p_order is null or p_order < s.demand_min or p_order > s.demand_max then
    raise exception 'Please order between % and % units', s.demand_min, s.demand_max;
  end if;

  d  := s.demand[p_round];
  pr := s.price * least(p_order, d) + s.salvage * greatest(p_order - d, 0) - p.unit_cost * p_order;

  -- store box openings (at most 1000 per round; bad rows are skipped)
  if jsonb_typeof(p_events) = 'array' then
    for ev in
      select e->>'box' box, (e->>'pos')::int pos,
             greatest(0, (e->>'t0')::numeric)::int t0, greatest(0, (e->>'t1')::numeric)::int t1,
             left(e->>'dev', 10) dev
        from jsonb_array_elements(p_events) with ordinality x(e, i)
       where e->>'box' in ('price','cost','salvage','mean','range','history')
         and (e->>'t0') ~ '^[0-9.]+$' and (e->>'t1') ~ '^[0-9.]+$'
         and (e->>'pos') ~ '^[1-6]$'
         and (e->>'t1')::numeric >= (e->>'t0')::numeric
         and (e->>'t1')::numeric < 86400000
       order by i
       limit 1000
    loop
      n := n + 1;
      if n = 1 then first := ev.box; end if;
      insert into mnv_events (participant_id, round, seq, box, position, t_open_ms, t_close_ms, device)
      values (p.id, p_round, n, ev.box, ev.pos, ev.t0, ev.t1, ev.dev);
      dw := jsonb_set(dw, array[ev.box], to_jsonb(coalesce((dw->>ev.box)::int, 0) + ev.t1 - ev.t0));
      op := jsonb_set(op, array[ev.box], to_jsonb(coalesce((op->>ev.box)::int, 0) + 1));
    end loop;
  end if;

  insert into mnv_decisions (participant_id, round, order_qty, demand, sales, leftover, shortage, profit,
                             decision_ms, blur_ms, blur_n, n_opens,
                             dwell_price, dwell_cost, dwell_salvage, dwell_mean, dwell_range, dwell_history,
                             opens_price, opens_cost, opens_salvage, opens_mean, opens_range, opens_history,
                             first_box)
  values (p.id, p_round, p_order, d, least(p_order, d), greatest(p_order - d, 0), greatest(d - p_order, 0), pr,
          case when p_decision_ms between 0 and 86400000 then p_decision_ms end,
          case when p_blur_ms between 0 and 86400000 then p_blur_ms end,
          case when p_blur_n between 0 and 100000 then p_blur_n end, n,
          coalesce((dw->>'price')::int,0), coalesce((dw->>'cost')::int,0), coalesce((dw->>'salvage')::int,0),
          coalesce((dw->>'mean')::int,0),  coalesce((dw->>'range')::int,0), coalesce((dw->>'history')::int,0),
          coalesce((op->>'price')::int,0), coalesce((op->>'cost')::int,0), coalesce((op->>'salvage')::int,0),
          coalesce((op->>'mean')::int,0),  coalesce((op->>'range')::int,0), coalesce((op->>'history')::int,0),
          first);

  if p_round = s.n_rounds then
    select sum(profit) into tot from mnv_decisions where participant_id = p.id;
    bon := least(s.bonus_cap, greatest(0, round(tot *
             (case when p.arm = 'high' then s.bonus_per_1000_high else s.bonus_per_1000_low end) / 1000, 2)));
    update mnv_participants set total_profit = tot, bonus = bon, finished_at = now() where id = p.id;
  end if;

  return _mnv_state(p.id);
end $$;

-- Optional end-of-study questionnaire
create or replace function public.mnv_survey(p_participant uuid, p_token uuid, p_answers jsonb)
returns json language plpgsql security definer set search_path = public as $$
begin
  if octet_length(p_answers::text) > 20000 then raise exception 'Answers too long'; end if;
  update mnv_participants set survey = coalesce(survey, p_answers)
   where id = p_participant and token = p_token and finished_at is not null;
  if not found then raise exception 'Saved session not found'; end if;
  return _mnv_state(p_participant);
end $$;

-- ---------------------------------------------------------------------
--  Row-level security: the anon key can only call the functions above
-- ---------------------------------------------------------------------
alter table public.mnv_studies      enable row level security;
alter table public.mnv_participants enable row level security;
alter table public.mnv_decisions    enable row level security;
alter table public.mnv_events       enable row level security;

revoke all on public.mnv_studies, public.mnv_participants, public.mnv_decisions, public.mnv_events from anon;

drop policy if exists mnv_studies_owner on public.mnv_studies;
create policy mnv_studies_owner on public.mnv_studies
  for all to authenticated using (owner = auth.uid()) with check (owner = auth.uid());

drop policy if exists mnv_participants_owner_sel on public.mnv_participants;
create policy mnv_participants_owner_sel on public.mnv_participants
  for select to authenticated
  using (exists (select 1 from mnv_studies s where s.id = study_id and s.owner = auth.uid()));
drop policy if exists mnv_participants_owner_del on public.mnv_participants;
create policy mnv_participants_owner_del on public.mnv_participants
  for delete to authenticated
  using (exists (select 1 from mnv_studies s where s.id = study_id and s.owner = auth.uid()));

drop policy if exists mnv_decisions_owner_sel on public.mnv_decisions;
create policy mnv_decisions_owner_sel on public.mnv_decisions
  for select to authenticated
  using (exists (select 1 from mnv_participants p join mnv_studies s on s.id = p.study_id
                  where p.id = participant_id and s.owner = auth.uid()));

drop policy if exists mnv_events_owner_sel on public.mnv_events;
create policy mnv_events_owner_sel on public.mnv_events
  for select to authenticated
  using (exists (select 1 from mnv_participants p join mnv_studies s on s.id = p.study_id
                  where p.id = participant_id and s.owner = auth.uid()));

revoke execute on function public.mnv_join(text, text, text, text, text, text, text)   from public;
revoke execute on function public.mnv_resume(uuid, uuid)                                  from public;
revoke execute on function public.mnv_intro_done(uuid, uuid, int, int)                    from public;
revoke execute on function public.mnv_submit(uuid, uuid, int, int, int, jsonb, int, int)  from public;
revoke execute on function public.mnv_survey(uuid, uuid, jsonb)                           from public;
revoke execute on function public._mnv_state(uuid)                                        from public, anon, authenticated;
revoke execute on function public._mnv_lock_params()  from public, anon, authenticated;
revoke execute on function public._mnv_draw_demand() from public, anon, authenticated;
revoke execute on function public._mnv_prepare(public.mnv_studies) from public, anon, authenticated;
grant execute on function public.mnv_join(text, text, text, text, text, text, text)  to anon, authenticated;
grant execute on function public.mnv_resume(uuid, uuid)                                 to anon, authenticated;
grant execute on function public.mnv_intro_done(uuid, uuid, int, int)                   to anon, authenticated;
grant execute on function public.mnv_submit(uuid, uuid, int, int, int, jsonb, int, int) to anon, authenticated;
grant execute on function public.mnv_survey(uuid, uuid, jsonb)                          to anon, authenticated;

-- ---------------------------------------------------------------------
--  Reporting views (security_invoker: the researcher sees only own rows)
-- ---------------------------------------------------------------------
create or replace view public.v_mnv_decisions with (security_invoker = true) as
select s.code as study_code, p.id as participant_id, p.prolific_pid, p.lab_id, p.arm,
       round(mnv_cr(s, p.arm), 3) as critical_ratio, p.unit_cost, s.price, s.salvage,
       s.mean_demand, mnv_qstar(s, p.arm) as qstar,
       d.round, d.order_qty, d.demand, d.sales, d.leftover, d.shortage, d.profit,
       -- pull-to-centre: 0 = ordered Q*, 1 = ordered mean demand
       round((d.order_qty - mnv_qstar(s, p.arm)) / nullif(s.mean_demand - mnv_qstar(s, p.arm), 0), 4)
         as ptc,
       d.order_qty - lag(d.order_qty) over w as order_change,
       lag(d.demand) over w - lag(d.order_qty) over w as last_demand_minus_order,
       d.decision_ms, d.blur_ms, d.blur_n, d.n_opens, d.first_box,
       d.dwell_price, d.dwell_cost, d.dwell_salvage, d.dwell_mean, d.dwell_range, d.dwell_history,
       d.opens_price, d.opens_cost, d.opens_salvage, d.opens_mean, d.opens_range, d.opens_history,
       d.dwell_price + d.dwell_cost + d.dwell_salvage + d.dwell_mean + d.dwell_range + d.dwell_history as dwell_total,
       round((d.dwell_cost + d.dwell_salvage)::numeric
             / nullif(d.dwell_price + d.dwell_cost + d.dwell_salvage + d.dwell_mean + d.dwell_range + d.dwell_history, 0), 4)
         as share_cost_salvage,
       round((d.dwell_mean + d.dwell_range)::numeric
             / nullif(d.dwell_price + d.dwell_cost + d.dwell_salvage + d.dwell_mean + d.dwell_range + d.dwell_history, 0), 4)
         as share_demand,
       array_position(p.box_order, 'cost') as pos_cost, array_position(p.box_order, 'salvage') as pos_salvage,
       array_position(p.box_order, 'mean') as pos_mean,
       s.show_params as params_visible
from mnv_decisions d
join mnv_participants p on p.id = d.participant_id
join mnv_studies s on s.id = p.study_id
window w as (partition by d.participant_id order by d.round);

create or replace view public.v_mnv_participants with (security_invoker = true) as
select s.code as study_code, p.id as participant_id, p.prolific_pid, p.prolific_study_id, p.prolific_session_id,
       p.lab_id, p.arm, p.unit_cost, mnv_qstar(s, p.arm) as qstar, array_to_string(p.box_order, ' ') as box_order,
       p.intro_ms, p.quiz_errors, p.total_profit, p.bonus, p.created_at, p.finished_at,
       count(d.*) as rounds_done,
       round(avg(d.order_qty), 2) as mean_order, round(avg(v.ptc), 4) as mean_ptc,
       round(avg(d.decision_ms)) as mean_decision_ms,
       sum(d.dwell_price) as dwell_price, sum(d.dwell_cost) as dwell_cost, sum(d.dwell_salvage) as dwell_salvage,
       sum(d.dwell_mean) as dwell_mean, sum(d.dwell_range) as dwell_range, sum(d.dwell_history) as dwell_history,
       round(sum(d.dwell_cost + d.dwell_salvage)::numeric
             / nullif(sum(d.dwell_price + d.dwell_cost + d.dwell_salvage + d.dwell_mean + d.dwell_range + d.dwell_history), 0), 4)
         as share_cost_salvage,
       round(avg((d.opens_cost > 0)::int), 3) as frac_rounds_cost_opened,
       round(avg((d.opens_salvage > 0)::int), 3) as frac_rounds_salvage_opened,
       sum(d.blur_ms) as blur_ms, p.survey, p.user_agent, p.screen,
       s.show_params as params_visible
from mnv_participants p
join mnv_studies s on s.id = p.study_id
left join mnv_decisions d on d.participant_id = p.id
left join v_mnv_decisions v on v.participant_id = p.id and v.round = d.round
group by s.id, p.id;

create or replace view public.v_mnv_events with (security_invoker = true) as
select s.code as study_code, p.prolific_pid, p.lab_id, p.arm, e.participant_id, e.round, e.seq, e.box,
       e.position, e.t_open_ms, e.t_close_ms, e.dwell_ms, e.device
from mnv_events e
join mnv_participants p on p.id = e.participant_id
join mnv_studies s on s.id = p.study_id;

revoke all on public.v_mnv_decisions, public.v_mnv_participants, public.v_mnv_events from anon;
grant select on public.v_mnv_decisions, public.v_mnv_participants, public.v_mnv_events to authenticated;
grant select, insert, update, delete on public.mnv_studies to authenticated;
grant select, delete on public.mnv_participants to authenticated;
grant select on public.mnv_decisions, public.mnv_events to authenticated;
