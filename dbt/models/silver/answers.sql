-- One row per answered or skipped question, cleaned and classified.
{%- set fruit = 'banana|strawberry|apple|melon|lolly' %}

with source as (

    select * from {{ source('bronze', 'answer_events') }}
    -- Real events from days when the owner only tested the game. Bronze keeps them.
    {% if var('owner_test_dates') %}
    where not (
        source = 'real'
        and (received_at at time zone 'Europe/Copenhagen')::date in (
            {%- for d in var('owner_test_dates') %}date '{{ d }}'{{ ', ' if not loop.last }}{% endfor -%}
        )
    )
    {% endif %}

),

-- event_id is set by the database, so a request the browser retried after a
-- lost response arrives twice with different IDs. Keep the first copy of each
-- question in a session.
deduplicated as (

    select
        *,
        row_number() over (
            partition by session_id, question_index
            order by received_at, event_id
        ) as copy_number
    from source

),

typed as (

    select
        event_id,
        session_id,
        source,
        language,
        topic,
        -- Set for topic 'mixed' only (from 2026-11-22). The meaning of operand_a and
        -- operand_b per task type is listed in supabase/migrations/0002_mixed_topic.sql.
        task_type,
        question_text,
        -- Set for topic 'spelling' only (from 2026-11-22): the correct spelling.
        -- given_answer is then the spelling the player picked of three. See
        -- supabase/migrations/0003_spelling_topic.sql.
        word,
        level,
        question_index,
        operand_a,
        operand_b,
        correct_answer,
        given_answer as given_answer_raw,
        case when given_answer ~ '^[0-9]{1,10}$' then given_answer::bigint end as given_answer,
        response_ms,
        client_ts as answered_at,
        client_ts at time zone 'Europe/Copenhagen' as answered_at_local,
        received_at,
        case
            when received_at >= '{{ var("rules_v2_from") }}'::timestamptz then 2
            else 1
        end as rules_version
    from deduplicated
    where copy_number = 1

),

with_outcome as (

    select
        *,
        case
            when given_answer_raw is null then 'skipped'
            when topic = 'spelling' then case when given_answer_raw = word then 'correct' else 'wrong' end
            when given_answer = correct_answer then 'correct'
            else 'wrong'
        end as outcome
    from typed

)

select
    event_id,
    session_id,
    source,
    language,
    topic,
    task_type,
    question_text,
    word,
    level,
    rules_version,
    question_index,
    operand_a,
    operand_b,
    correct_answer,
    given_answer_raw,
    given_answer,
    outcome,
    outcome = 'correct' as is_correct,

    -- First matching rule wins, so the order is part of the definition.
    case when outcome = 'wrong' then
        case
            -- Spelling has one error type: the player picked a misspelling.
            when topic = 'spelling'
                then 'misspelling'
            when abs(given_answer - correct_answer) = 1
                then 'off_by_one'
            when topic = 'addition'
                and given_answer = {{ column_digits('operand_a', 'operand_b', 'add_no_carry') }}
                then 'carry_borrow'
            when topic = 'subtraction'
                and given_answer = {{ column_digits('operand_a', 'operand_b', 'sub_no_borrow') }}
                then 'carry_borrow'
            when correct_answer >= 10
                and given_answer = reverse(correct_answer::text)::bigint
                then 'reversed_digits'
            when (topic = 'addition' and given_answer in (abs(operand_a - operand_b), operand_a * operand_b))
                or (topic = 'subtraction' and given_answer = operand_a + operand_b)
                or (topic = 'multiplication' and given_answer = operand_a + operand_b)
                or (topic = 'division' and given_answer in (operand_a - operand_b, operand_a * operand_b))
                -- Mixed puzzles: went the wrong way in a sequence (16, 12, 8, 4 -> 0),
                -- added instead of halving or subtracting, used the count instead of
                -- dividing by it, or added rows and columns.
                or (task_type = 'sequence' and given_answer = 2 * operand_a - correct_answer)
                or (task_type = 'symbol' and given_answer = operand_a + operand_b)
                or (task_type = 'price' and given_answer in (operand_a - operand_b, operand_a + operand_b))
                or (task_type = 'array' and given_answer = operand_a + operand_b)
                then 'wrong_operation'
            when (topic = 'multiplication' or task_type = 'array')
                and given_answer in (
                    operand_a * (operand_b - 1), operand_a * (operand_b + 1),
                    (operand_a - 1) * operand_b, (operand_a + 1) * operand_b
                )
                then 'table_neighbor'
            -- A unit conversion off by a power of ten: 3 km = 300 m, 200 cm = 20 m.
            when task_type = 'unit'
                and (given_answer = correct_answer * 10 or given_answer * 10 = correct_answer)
                then 'unit_slip'
            -- More digits than the answer and over twice its size: a guess or a stray key.
            when length(given_answer_raw) > length(correct_answer::text)
                and given_answer > 2 * correct_answer
                then 'implausible'
            else 'other'
        end
    end as error_type,

    response_ms,
    response_ms < 250 and outcome <> 'skipped' as is_too_fast,
    -- The browser writes question_text, word and given_answer freely. Only text the
    -- game itself can produce is known, so made-up text never reaches the public
    -- dashboard (security audit 2026-12-09). Formats mirror the generators in
    -- game/index.html; the word list is the spelling_words seed.
    case
        when topic in ('addition', 'subtraction', 'multiplication', 'division')
            then given_answer_raw is null or given_answer_raw ~ '^[0-9]{1,10}$'
        when topic = 'mixed' then
            (given_answer_raw is null or given_answer_raw ~ '^[0-9]{1,10}$')
            and case task_type
                when 'sequence' then question_text ~ '^[0-9]+(, [0-9]+){3}, \?$'
                when 'unit' then question_text ~ '^[0-9]+(\.[0-9]+)? (m|cm|km|h|min|kg|g|s|day) = \? (m|cm|km|h|min|kg|g|s|day)$'
                when 'symbol' then question_text ~ '^(A\+A=[0-9]+; A=\?|A(\+A){1,2}=[0-9]+; A\+B=[0-9]+; B=\?)$'
                when 'price' then question_text ~ ('^[0-9]+ ({{ fruit }})=[0-9]+; (({{ fruit }})=\?|[0-9]+ ({{ fruit }})\+[0-9]+ ({{ fruit }})=[0-9]+; ({{ fruit }})=\?)$')
                when 'array' then question_text ~ '^[0-9]+x[0-9]+ grid$'
                else false
            end
        when topic = 'spelling' then exists (
            select 1 from {{ ref('spelling_words') }} w
            where w.word = with_outcome.word
              and (with_outcome.given_answer_raw is null
                   or with_outcome.given_answer_raw in (w.word, w.wrong_1, w.wrong_2))
        )
        else false
    end as is_known_question,
    answered_at,
    answered_at_local,
    answered_at_local::date as answer_date_local,
    extract(hour from answered_at_local)::int as answer_hour_local,
    received_at,
    -- Real events should arrive within seconds. Simulated days are loaded later by design.
    source = 'real' and abs(extract(epoch from received_at - answered_at)) > 3600 as is_clock_skewed,
    -- Real answers received in an hour with more than var spam_events_per_hour of them.
    -- A bot can send answers at human speed to questions the game really asks, so
    -- volume is the flag left. Such hours stay in silver and leave the dashboard
    -- (load review 2026-12-19).
    source = 'real'
        and count(*) over (partition by source, date_trunc('hour', received_at))
            > {{ var('spam_events_per_hour') }} as is_burst_hour

from with_outcome
