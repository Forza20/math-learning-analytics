-- Every simulated question must pass is_known_question. The simulator mirrors the
-- game's generators, so a failure here means the format checks in silver/answers.sql
-- no longer match the game and would hide real answers from the dashboard.
select event_id, topic, task_type, question_text, word, given_answer_raw
from {{ ref('answers') }}
where source = 'simulated'
  and not is_known_question
