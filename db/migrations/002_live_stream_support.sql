-- Add live stream tracking columns and expose live flags in schedule/tournament views.
ALTER TABLE public.videos
  ADD COLUMN IF NOT EXISTS is_live BOOLEAN NOT NULL DEFAULT FALSE,
  ADD COLUMN IF NOT EXISTS live_status TEXT NOT NULL DEFAULT 'vod',
  ADD COLUMN IF NOT EXISTS live_head_sq INTEGER;

ALTER TABLE public.matches
  ADD COLUMN IF NOT EXISTS start_sq INTEGER;

CREATE OR REPLACE VIEW public.v_tournament_schedule AS
SELECT
  t.name AS tournament,
  t.year,
  to_char((m.video_offset_seconds || ' second'::text)::interval, 'HH24:MI:SS'::text) AS match_time,
  m.video_offset_seconds,
  m.duration_seconds,
  v.upload_date,
  v.youtube_id,
  v.title AS video_title,
  v.day,
  m.is_doubles,
  (SELECT string_agg(p.name::text, ' & '::text ORDER BY p.name::text)
     FROM match_participants mp JOIN players p ON mp.player_id = p.id
    WHERE mp.match_id = m.id AND mp.side = 'A'::text) AS team_a,
  (SELECT string_agg(p.name::text, ' & '::text ORDER BY p.name::text)
     FROM match_participants mp JOIN players p ON mp.player_id = p.id
    WHERE mp.match_id = m.id AND mp.side = 'B'::text) AS team_b,
  m.session,
  max(v.upload_date) OVER (PARTITION BY t.id, v.day, m.session) AS effective_timestamp,
  t.category,
  t.wtt_event_id,
  t.wtt_start_date,
  t.wtt_end_date,
  (SELECT string_agg(p.wtt_country::text, ' / '::text ORDER BY p.name::text)
     FROM match_participants mp JOIN players p ON mp.player_id = p.id
    WHERE mp.match_id = m.id AND mp.side = 'A'::text) AS team_a_country,
  (SELECT string_agg(p.wtt_country::text, ' / '::text ORDER BY p.name::text)
     FROM match_participants mp JOIN players p ON mp.player_id = p.id
    WHERE mp.match_id = m.id AND mp.side = 'B'::text) AS team_b_country,
  m.wtt_match_id,
  m.wtt_round,
  m.wtt_gender,
  m.wtt_score,
  m.wtt_game_scores,
  m.wtt_match_start_utc,
  COALESCE(m.wtt_round, 'Round Match'::character varying) AS stage,
  COALESCE(m.stage_order, 1) AS stage_order,
  COALESCE(m.is_broadcast_match, false) AS is_broadcast_match,
  v.is_live,
  v.live_status,
  m.start_sq
FROM matches m
  JOIN tournaments t ON m.tournament_id = t.id
  JOIN videos v ON m.video_id = v.id;

CREATE OR REPLACE VIEW public.v_tournaments AS
SELECT
  t.id,
  t.name,
  t.year,
  count(m.id)::integer AS match_count,
  max(v.upload_date) AS last_upload,
  t.category,
  t.wtt_event_id,
  t.wtt_start_date,
  t.wtt_end_date,
  bool_or(v.is_live) AS has_live
FROM tournaments t
  JOIN matches m ON m.tournament_id = t.id
  JOIN videos v ON m.video_id = v.id
GROUP BY t.id, t.name, t.year, t.category, t.wtt_event_id, t.wtt_start_date, t.wtt_end_date
ORDER BY max(v.upload_date) DESC;
