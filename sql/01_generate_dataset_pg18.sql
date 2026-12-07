--- Schema Setup
DROP SCHEMA IF EXISTS psych_synth CASCADE;
CREATE SCHEMA psych_synth;
SET search_path = psych_synth, public;

--- Random generation and z_norm
SELECT setseed(0.4242);

CREATE OR REPLACE FUNCTION z_norm()
RETURNS double precision
LANGUAGE SQL
VOLATILE
AS 'SELECT sqrt(-2.0 * ln(greatest(random(),1e-12))) * cos(2.0*pi()*random())';

--- clamp restricts value within realistic bounds
CREATE OR REPLACE FUNCTION clamp(
	x double precision,
	lo double precision,
	hi double precision
)
RETURNS double precision 
LANGUAGE SQL
IMMUTABLE
AS 'SELECT least(greatest(x, lo), hi)';

--- this converts a continuous psychological value into a 1-5 Likert response
CREATE OR REPLACE FUNCTION likert5(x double precision)
RETURNS smallint
LANGUAGE SQL
IMMUTABLE
AS '
	SELECT CASE
		WHEN x < -1.20 THEN 1
		WHEN x < -0.35 THEN 2
		WHEN x < 0.35 THEN 3
		WHEN x < 1.20 THEN 4
		ELSE 5
	END::smallint
	';

CREATE TABLE generation_spec (
	parameter text PRIMARY KEY,
	value text NOT NULL,
	notes text
);

--- stores metadata about the dataset
INSERT INTO generation_spec VALUES
('dataset_name', 'Synthetic Psychology Survey Dataset', 'Personal project dataset'),
('synthetic_status', '100% synthetic', 'No real participant data used'),
('sample_size', '2000', 'Number of synthetic participants'),
('design', 'cross-sectional online survey', 'One survey session per participant'),
('constructs', 'stress, wellbeing, sleep_quality, social_support', 'Generated using latent variables'),
('response_scale', '1-5 Likert', '1 = strongly disagree, 5 = strongly agree'),
('intended_use', 'data analysis practice, dashboarding, ML pipeline testing', 'Not for clinical inference');
SELECT * FROM psych_synth.generation_spec;

CREATE TABLE participant (
	participant_id text PRIMARY KEY,
	age_years int NOT NULL CHECK (age_years between 18 and 70),
	age_group text NOT NULL,
	gender text NOT NULL,
	country text NOT NULL,
	education_level text NOT NULL,
	employment_status text NOT NULL,
	is_student boolean NOT NULL,
	created_at date NOT NULL DEFAULT current_date
);

--- creates 2000 synthetic participants
WITH ids AS (
	SELECT generate_series(1, 2000) AS n
),
r AS MATERIALIZED (  --- materialized tells to calculate the Common Table Expression once and store the intermediate result because random () is volatile
	SELECT
		n,
		random() AS age_mix, 
		random() AS gender_u,
		random() AS country_u,
		random() AS education_u,
		random() AS student_u,
		random() AS employment_u
	FROM ids
),
a AS(
	SELECT
		n,
		floor(
			CASE   --- creates more younger adults and fewer older adults to become realistic
				WHEN age_mix < 0.45 THEN 18 + random() * 12
				WHEN age_mix < 0.80 THEN 30 + random() * 20
				ELSE 50 + random() * 20
			END
		)::int AS age_years,

		CASE
			WHEN gender_u < 0.48 THEN 'woman'
			WHEN gender_u < 0.94 THEN 'man'
			WHEN gender_u < 0.98 THEN 'non-binary'
			WHEN gender_u < 0.99 THEN 'self-describe'
			ELSE 'prefer_not_to_say'
		END AS gender,

		CASE
			WHEN country_u < 0.65 THEN 'United Kingdom'
			WHEN country_u < 0.77 THEN 'Ireland'
			WHEN country_u < 0.85 THEN 'Germany'
			WHEN country_u < 0.93 THEN 'Spain'
			ELSE 'Other Europe'
		END AS country,

		CASE
			WHEN education_u < 0.18 THEN 'secondary'
			WHEN education_u < 0.43 THEN 'some_college'
			WHEN education_u < 0.73 THEN 'undergraduate'
			WHEN education_u < 0.93 THEN 'postgraduate'
			ELSE 'doctorate_or_professional'
		END AS education_level,

		student_u,
		employment_u
	FROM r
),
b AS (
	SELECT 
		*,
		CASE 
			WHEN age_years <= 24 THEN student_u < 0.62 
			WHEN age_years <= 34 THEN student_u < 0.23
			ELSE student_u < 0.05
		END AS is_student
	FROM a
),
c AS (
	SELECT
		*,
		CASE
			WHEN is_student AND employment_u < 0.65 THEN 'student'
			WHEN is_student AND employment_u < 0.85 THEN 'employed_part_time'
			WHEN is_student THEN 'employed_full_time'
			WHEN employment_u < 0.62 THEN 'employed_full_time'
			WHEN employment_u < 0.77 THEN 'employed_part_time'
			ELSE 'retired_or_other'
		END AS employment_status
	FROM b
)
INSERT INTO participant (
	participant_id,
	age_years,
	age_group,
	gender,
	country,
	education_level,
	employment_status,
	is_student
)
SELECT
	'P' || lpad(n::text, 6, '0') AS participant_id,  --- those numbers are converted into participant IDs
	age_years,
	CASE
		WHEN age_years BETWEEN 18 AND 24 THEN '18-24'
		WHEN age_years BETWEEN 25 AND 34 THEN '25-34'
		WHEN age_years BETWEEN 35 AND 44 THEN '35-44'
		WHEN age_years BETWEEN 45 AND 54 THEN '45-54'
		WHEN age_years BETWEEN 55 AND 64 THEN '55-64'
		ELSE '65-70'
	END AS age_group,
	gender,
	country,
	education_level,
	employment_status,
	is_student
FROM c;

/* to check
SELECT COUNT(*) FROM participant;

SELECT age_group, COUNT(*)
FROM participant
GROUP BY age_group
ORDER BY age_group;

SELECT gender, COUNT(*)
FROM participant
GROUP BY gender
ORDER BY COUNT(*) DESC;
*/

CREATE TABLE survey_session (
    session_id bigserial PRIMARY KEY,
    participant_id text NOT NULL REFERENCES participant(participant_id),
    consent_given boolean NOT NULL DEFAULT true,
    started_at timestamp NOT NULL,
    completed_at timestamp NOT NULL,
    completion_time_sec int NOT NULL,
    device_type text NOT NULL,
    attention_check_passed boolean NOT NULL,
    excluded_from_analysis boolean NOT NULL DEFAULT false,
    exclusion_reason text
);  --- each participant gets one synthetic survey session

WITH r AS MATERIALIZED (
	SELECT
		participant_id,
		random() AS start_day_u,
		random() AS start_minute_u,
		random() AS device_u,
		random() AS attention_u,
		z_norm() AS time_error
	FROM participant
),
s AS (
	SELECT
		participant_id,

		timestamp '2026-01-01 08:00:00'
			+ floor(start_day_u * 90)::int * interval '1 day'
			+ floor(start_minute_u * 720)::int * interval '1 minute'
			AS started_at,

		clamp(620 + 170 * time_error, 180, 1800)::int AS completion_time_sec,  --- 3 to 30 min to be realistic

		CASE
			WHEN device_u < 0.55 THEN 'mobile'
			WHEN device_u < 0.90 THEN 'desktop'
			ELSE 'tablet'
		END AS device_type,

		attention_u
	FROM r
)
INSERT INTO survey_session (
	participant_id,
	consent_given,
	started_at,
	completed_at,
	completion_time_sec,
	device_type,
	attention_check_passed
)
SELECT
	participant_id,
	true,
	started_at,
	started_at + completion_time_sec * interval '1 second',
	completion_time_sec,
	device_type,
	CASE
		WHEN completion_time_sec < 240 THEN attention_u > 0.25
		ELSE attention_u > 0.04
	END AS attention_check_passed
FROM s;

CREATE TABLE psych_latent(
	participant_id text PRIMARY KEY REFERENCES participant(participant_id),
	neuroticism_z double precision NOT NULL,
	workload_z double precision NOT NULL,
	social_support_z double precision NOT NULL,
	sleep_quality_z double precision NOT NULL,
	stress_z double precision NOT NULL,
	wellbeing_z double precision NOT NULL
);

--- generates latent scores from random noise
WITH n AS MATERIALIZED (
	SELECT 
		p.*,
		z_norm() AS e_neuro,
		z_norm() AS e_work,
		z_norm() AS e_support,
		z_norm() AS e_sleep,
		z_norm() AS e_stress,
		z_norm() AS e_well
	FROM participant p
),
l1 AS (
	SELECT
		*,

		clamp(
			e_neuro
			+ CASE
				WHEN gender = 'woman' THEN 0.10
				WHEN gender = 'non-binary' THEN 0.15
				ELSE 0.00
			END,
			-3, 3
		) AS neuroticism_calc,

		clamp(
			CASE
				WHEN employment_status = 'student' THEN 0.45
				WHEN employment_status = 'employed_full_time' THEN 0.35
				WHEN employment_status = 'employed_part_time' THEN 0.10
				WHEN employment_status = 'not_employed' THEN -0.05
				ELSE -0.10
			END
			+ CASE WHEN is_student THEN 0.15 ELSE 0.00 END
			+ 0.75 * e_work, 
			-3, 3
		) AS workload_calc
	FROM n
),
l2 AS (
	SELECT 
		*,
		clamp(
			0.15 * ((age_years - 35)::double precision / 20.0)
			- 0.10 * neuroticism_calc
			+ CASE WHEN employment_status = 'not_employed' THEN -0.15 ELSE 0.00 END
			+ 0.85 * e_support,
			-3, 3
		) AS social_support_calc
	FROM l1
),
l3 AS (
	SELECT
		*,
		clamp(
			0.35 * social_support_calc
			- 0.25 * workload_calc
			- 0.20 * neuroticism_calc
			+ 0.70 * e_sleep,
			-3, 3
		) AS sleep_quality_calc
	FROM l2
),
l4 AS (
	SELECT
		*,
		clamp(
			0.55 * neuroticism_calc
			+ 0.45 * workload_calc
			- 0.45 * sleep_quality_calc
			- 0.30 * social_support_calc
			+ 0.70 * e_stress,
			-3, 3
		) AS stress_calc
	FROM l3
),
l5 AS (
	SELECT
		*,
		clamp(
			0.55 * sleep_quality_calc
			+ 0.45 * social_support_calc
			- 0.55 * stress_calc
			- 0.20 * neuroticism_calc
			+ 0.70 * e_well,
			-3, 3
		) AS wellbeing_calc
	FROM l4
)
INSERT INTO psych_latent (
	participant_id,
	neuroticism_z,
	workload_z,
	social_support_z,
	sleep_quality_z,
	stress_z,
	wellbeing_z
)
SELECT
	participant_id,
	neuroticism_calc,
	workload_calc,
	social_support_calc,
	sleep_quality_calc,
	stress_calc,
	wellbeing_calc
FROM l5;

--- each row is one questionaire item
CREATE TABLE scale_item (
    item_id text PRIMARY KEY,
    construct text NOT NULL,
    item_order int NOT NULL,
    item_text text NOT NULL,
    reverse_scored boolean NOT NULL DEFAULT false,
    response_min smallint NOT NULL DEFAULT 1,
    response_max smallint NOT NULL DEFAULT 5,
    response_labels jsonb NOT NULL DEFAULT
        '{"1":"Strongly disagree","2":"Disagree","3":"Neither agree nor disagree","4":"Agree","5":"Strongly agree"}'::jsonb
);

INSERT INTO scale_item (
    item_id,
    construct,
    item_order,
    item_text,
    reverse_scored
)
VALUES
-- Stress
('STR01', 'stress', 1,  'I felt overloaded by everyday demands.', false),
('STR02', 'stress', 2,  'I found it difficult to relax after daily responsibilities.', false),
('STR03', 'stress', 3,  'Small problems felt harder to deal with than usual.', false),
('STR04', 'stress', 4,  'I felt able to manage competing demands.', true),
('STR05', 'stress', 5,  'I felt under pressure during a typical day.', false),
('STR06', 'stress', 6,  'I felt calm when handling routine challenges.', true),

-- Wellbeing
('WEL01', 'wellbeing', 7,  'I felt optimistic about my day-to-day life.', false),
('WEL02', 'wellbeing', 8,  'I felt that my activities were meaningful.', false),
('WEL03', 'wellbeing', 9,  'I had enough energy for the things I wanted to do.', false),
('WEL04', 'wellbeing', 10, 'I felt disconnected from things that usually matter to me.', true),
('WEL05', 'wellbeing', 11, 'I felt satisfied with how my week was going.', false),
('WEL06', 'wellbeing', 12, 'I struggled to find enjoyment in ordinary activities.', true),

-- Sleep quality
('SLP01', 'sleep_quality', 13, 'My sleep felt restorative.', false),
('SLP02', 'sleep_quality', 14, 'I woke feeling refreshed.', false),
('SLP03', 'sleep_quality', 15, 'I had difficulty falling asleep.', true),
('SLP04', 'sleep_quality', 16, 'I slept through the night without frequent waking.', false),
('SLP05', 'sleep_quality', 17, 'My sleep schedule felt consistent.', false),
('SLP06', 'sleep_quality', 18, 'I felt tired soon after waking.', true),

-- Social support
('SUP01', 'social_support', 19, 'I felt I had people I could rely on.', false),
('SUP02', 'social_support', 20, 'I had someone to talk to when things were difficult.', false),
('SUP03', 'social_support', 21, 'I felt emotionally supported by people around me.', false),
('SUP04', 'social_support', 22, 'I felt isolated when I needed help.', true),
('SUP05', 'social_support', 23, 'I felt valued by people close to me.', false),
('SUP06', 'social_support', 24, 'I felt that no one understood what I was going through.', true);

--- each row is one response to one item by one participant
CREATE TABLE item_response (
    response_id bigserial PRIMARY KEY,
    session_id bigint NOT NULL REFERENCES survey_session(session_id),
    participant_id text NOT NULL REFERENCES participant(participant_id),
    item_id text NOT NULL REFERENCES scale_item(item_id),
    response_value smallint NOT NULL CHECK (response_value BETWEEN 1 AND 5),
    response_ts timestamp NOT NULL
);

WITH target AS (
	SELECT
		s.session_id,
		s.participant_id,
		s.started_at,
		s.completion_time_sec,
		i.item_id,
		i.construct,
		i.item_order,
		i.reverse_scored,

		l.stress_z,
		l.wellbeing_z,
		l.sleep_quality_z,
		l.social_support_z,

		CASE
			WHEN i.construct = 'stress' THEN l.stress_z
			WHEN i.construct = 'wellbeing' THEN l.wellbeing_z
			WHEN i.construct = 'sleep_quality' THEN l.sleep_quality_z
			WHEN i.construct = 'social_support' THEN l.social_support_z
		END AS construct_z
	FROM survey_session s
	JOIN psych_latent l
		ON s.participant_id = l.participant_id
	CROSS JOIN scale_item i
	WHERE s.consent_given = true
),
r AS MATERIALIZED (
	SELECT
		*,
		random() AS missing_u,
		random() AS time_u,
		z_norm() AS item_error,

		clamp(
			0.015
			+ 0.002 * item_order
			+ greatest(stress_z, 0) * 0.005,
			0,
			0.12
		) AS missing_probability
	FROM target
)
INSERT INTO item_response (
	session_id,
	participant_id,
	item_id,
	response_value,
	response_ts
)
SELECT
	session_id,
	participant_id,
	item_id,

	likert5(
		CASE
			WHEN reverse_scored THEN -construct_z
			ELSE construct_z
		END
		+ 0.65 * item_error
	) AS response_value,

	started_at + floor(time_u * completion_time_sec)::int * interval '1 second'
		AS response_ts
FROM r
WHERE missing_u > missing_probability; --- means some item responses are not inserted into item_response
--- missing responses are represented by the absence of a row

CREATE TABLE behaviour_snapshot (
    participant_id text PRIMARY KEY REFERENCES participant(participant_id),
    avg_sleep_hours numeric(3,1) NOT NULL,
    screen_time_hours numeric(3,1) NOT NULL,
    exercise_days_per_week int NOT NULL CHECK (exercise_days_per_week BETWEEN 0 AND 7),
    caffeine_cups_per_day int NOT NULL CHECK (caffeine_cups_per_day BETWEEN 0 AND 8),
    work_study_hours_per_week numeric(4,1) NOT NULL
);

WITH r AS MATERIALIZED (
	SELECT
		l.*,
		p.employment_status,
		p.is_student,
		z_norm() AS e_sleep_hours,
		z_norm() AS e_screen,
		z_norm() AS e_exercise,
		z_norm() AS e_caffeine,
		z_norm() AS e_hours
	FROM psych_latent l
	JOIN participant p
		ON l.participant_id = p.participant_id
)
INSERT INTO behaviour_snapshot (
	participant_id,
	avg_sleep_hours,
	screen_time_hours,
	exercise_days_per_week,
	caffeine_cups_per_day,
	work_study_hours_per_week
)
SELECT
	participant_id,

	round(
		clamp(
			7.1
			+ 0.45 * sleep_quality_z
			-0.21 * stress_z
			+ 0.50 * e_sleep_hours,
			3.5,
			10.5
		)::numeric,
		1
	) AS avg_sleep_hours,

	round(
		clamp(
			4.8
			+ 0.40 * stress_z
			- 0.20 * wellbeing_z
			+ 1.20 * e_screen,
			0.2,
			14.0
		)::numeric,
		1
	) AS screen_time_hours,

	clamp(
		round(
			3.0
			+ 0.45 * wellbeing_z
			- 0.30 * stress_z
			+ 1.10 * e_exercise
		),
		0,
		7
	)::int AS exercise_days_per_week,

	clamp(
		round(
			1.5
			+ 0.25 * stress_z
			+ 0.20 * workload_z
			+ 0.70 * e_caffeine
		),
		0,
		8
	)::int AS caffeine_cups_per_day,

	round(
		clamp(
			CASE
				WHEN employment_status = 'student' THEN 28
                WHEN employment_status = 'employed_full_time' THEN 39
                WHEN employment_status = 'employed_part_time' THEN 22
                WHEN employment_status = 'not_employed' THEN 8
                ELSE 12
			END
			+ 3.5 * workload_z
			+ 3.0 * e_hours,
			0,
			70
		)::numeric,
		1
	) AS work_study_hours_per_week
FROM r;
	
CREATE TABLE scale_score AS
WITH expected AS (
	SELECT
		construct,
		count(*)::int AS n_items
	FROM scale_item
	GROUP BY construct
),
scored AS (
	SELECT
		ir.participant_id,
		si.construct,
		si.item_id,
		CASE
			WHEN si.reverse_scored THEN 6 - ir.response_value
			ELSE ir.response_value
		END::numeric AS scored_value
	FROM item_response ir
	JOIN scale_item si
		ON ir.item_id = si.item_id
),
agg AS (
	SELECT
		participant_id,
		construct,
		count(*)::int AS n_answered,
		sum(scored_value)::numeric AS scale_sum,
		avg(scored_value)::numeric AS scale_mean
	FROM scored
	GROUP BY participant_id, construct
)
SELECT
	p.participant_id,
	e.construct,
	e.n_items,
	coalesce(a.n_answered, 0) AS n_answered,

	CASE
		WHEN coalesce(a.n_answered, 0) >= ceil(0.70 * e.n_items)::int  --- the script only calculates if the participant answered 70% of the items for that construct
		THEN round(a.scale_sum, 2)  --- if answered fewer than 5, the score becomes NULL.
		ELSE NULL
	END AS scale_sum,

	CASE
		WHEN coalesce(a.n_answered, 0) >= ceil(0.70 * e.n_items)::int
		THEN round(a.scale_mean, 2)
		ELSE NULL
	END AS scale_mean,

	round(
		1 - coalesce(a.n_answered, 0)::numeric / e.n_items,
		3
	) AS missing_prop,

	coalesce(a.n_answered, 0) >= ceil(0.70 * e.n_items)::int AS score_valid
FROM participant p
CROSS JOIN expected e
LEFT JOIN agg a
	ON p.participant_id = a.participant_id
	AND e.construct = a.construct;

CREATE OR REPLACE VIEW analysis_dataset AS
WITH scores AS (
    SELECT
        participant_id,
        max(scale_mean) FILTER (WHERE construct = 'stress') AS stress_mean,
        max(scale_mean) FILTER (WHERE construct = 'wellbeing') AS wellbeing_mean,
        max(scale_mean) FILTER (WHERE construct = 'sleep_quality') AS sleep_quality_mean,
        max(scale_mean) FILTER (WHERE construct = 'social_support') AS social_support_mean
    FROM scale_score
    WHERE score_valid = true
    GROUP BY participant_id
)
SELECT
    p.participant_id,
    p.age_years,
    p.age_group,
    p.gender,
    p.country,
    p.education_level,
    p.employment_status,
    p.is_student,

    s.completion_time_sec,
    s.device_type,
    s.attention_check_passed,

    b.avg_sleep_hours,
    b.screen_time_hours,
    b.exercise_days_per_week,
    b.caffeine_cups_per_day,
    b.work_study_hours_per_week,

    scores.stress_mean,
    scores.wellbeing_mean,
    scores.sleep_quality_mean,
    scores.social_support_mean,

    (
        s.attention_check_passed = false
        OR s.completion_time_sec < 240
    ) AS suggested_exclusion
FROM participant p
JOIN survey_session s
    ON p.participant_id = s.participant_id
LEFT JOIN behaviour_snapshot b
    ON p.participant_id = b.participant_id
LEFT JOIN scores
    ON p.participant_id = scores.participant_id;

CREATE TABLE codebook(
	table_name text NOT NULL,
	variable_name text NOT NULL,
	variable_type text NOT NULL,
	description text NOT NULL,
	allowed_values text,
	PRIMARY KEY (table_name, variable_name)
);

INSERT INTO codebook VALUES
('participant', 'participant_id', 'text', 'Anonymous synthetic participant identifier', 'P000001, P000002, etc.'),
('participant', 'age_years', 'integer', 'Synthetic age in years', '18 to 70'),
('participant', 'age_group', 'categorical', 'Age band', '18-24, 25-34, 35-44, 45-54, 55-64, 65-70'),
('participant', 'gender', 'categorical', 'Synthetic gender category', 'woman, man, non_binary, self_describe, prefer_not_to_say'),
('participant', 'country', 'categorical', 'Synthetic country category', 'United Kingdom, Ireland, Germany, Spain, Other Europe'),
('participant', 'education_level', 'categorical', 'Highest education level category', 'secondary, some_college, undergraduate, postgraduate, doctorate_or_professional'),
('participant', 'employment_status', 'categorical', 'Synthetic employment category', 'student, employed_full_time, employed_part_time, not_employed, retired_or_other'),

('survey_session', 'completion_time_sec', 'integer', 'Synthetic survey completion time in seconds', '180 to 1800'),
('survey_session', 'device_type', 'categorical', 'Synthetic device used to complete survey', 'mobile, desktop, tablet'),
('survey_session', 'attention_check_passed', 'boolean', 'Synthetic attention check indicator', 'true, false'),

('scale_item', 'item_id', 'text', 'Questionnaire item identifier', 'STR01, WEL01, SLP01, SUP01, etc.'),
('scale_item', 'construct', 'categorical', 'Psychological construct measured by item', 'stress, wellbeing, sleep_quality, social_support'),
('scale_item', 'reverse_scored', 'boolean', 'Whether item is reverse-scored before computing scale score', 'true, false'),

('item_response', 'response_value', 'integer', 'Raw Likert response', '1 to 5'),

('scale_score', 'scale_mean', 'numeric', 'Mean score after reverse scoring where applicable', '1 to 5'),
('scale_score', 'score_valid', 'boolean', 'Whether enough items were answered to compute a score', 'true, false'),

('behaviour_snapshot', 'avg_sleep_hours', 'numeric', 'Synthetic average sleep hours per night', '3.5 to 10.5'),
('behaviour_snapshot', 'screen_time_hours', 'numeric', 'Synthetic daily screen time in hours', '0.2 to 14.0'),
('behaviour_snapshot', 'exercise_days_per_week', 'integer', 'Synthetic days of exercise per week', '0 to 7'),
('behaviour_snapshot', 'caffeine_cups_per_day', 'integer', 'Synthetic caffeine consumption per day', '0 to 8'),

('analysis_dataset', 'suggested_exclusion', 'boolean', 'Suggested exclusion flag based on attention check or very short completion time', 'true, false');

SELECT 'participant' AS table_name, COUNT(*) FROM psych_synth.participant
UNION ALL
SELECT 'survey_session', COUNT(*) FROM psych_synth.survey_session
UNION ALL
SELECT 'scale_item', COUNT(*) FROM psych_synth.scale_item
UNION ALL
SELECT 'item_response', COUNT(*) FROM psych_synth.item_response
UNION ALL
SELECT 'scale_score', COUNT(*) FROM psych_synth.scale_score
UNION ALL
SELECT 'behaviour_snapshot', COUNT(*) FROM psych_synth.behaviour_snapshot;

SELECT
	construct,
	round(avg(missing_prop), 3) AS avg_missing_prop,
	count(*) FILTER (WHERE score_valid = false) AS invalid_score,
	count(*) AS total_scores 
FROM psych_synth.scale_score
GROUP BY construct
ORDER BY construct;

SELECT
	construct,
	count(*) FILTER (WHERE score_valid = true) AS valid_n,
	round(avg(scale_mean), 2) AS mean_score,
	round(stddev_samp(scale_mean), 2) AS sd_score,
	min(scale_mean) AS min_score,
	max(scale_mean) AS max_score
FROM psych_synth.scale_score
WHERE score_valid = true
GROUP BY construct
ORDER BY construct; 

WITH d AS (
    SELECT *
    FROM psych_synth.analysis_dataset
    WHERE suggested_exclusion = false
)
SELECT
    round(corr(stress_mean, wellbeing_mean)::numeric, 3) AS r_stress_wellbeing,
    round(corr(stress_mean, sleep_quality_mean)::numeric, 3) AS r_stress_sleep,
    round(corr(stress_mean, social_support_mean)::numeric, 3) AS r_stress_support,
    round(corr(sleep_quality_mean, wellbeing_mean)::numeric, 3) AS r_sleep_wellbeing,
    round(corr(social_support_mean, wellbeing_mean)::numeric, 3) AS r_support_wellbeing
FROM d;


