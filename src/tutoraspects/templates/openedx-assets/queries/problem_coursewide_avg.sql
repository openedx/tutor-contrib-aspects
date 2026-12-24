-- One row per problem and learner, or only the selected learners when a user filter
-- is set. The coursewide values come from every learner, so they stay when the
-- selected learner has not submitted the problem.
with
    problems as (
        select
            coursewide.org as org,
            coursewide.course_key as course_key,
            coursewide.problem_id as problem_id,
            any(coursewide.course_order) as course_order,
            any(coursewide.problem_link) as problem_link,
            any(coursewide.graded) as graded,
            any(
                coursewide.avg_correct_attempts_coursewide
            ) as avg_correct_attempts_coursewide,
            any(
                coursewide.avg_incorrect_attempts_coursewide
            ) as avg_incorrect_attempts_coursewide,
            any(coursewide.coursewide_percent_correct) as coursewide_percent_correct
        from {{ DBT_PROFILE_TARGET_DATABASE }}.dim_problem_coursewide_avg coursewide
        where 1 = 1 {% include 'openedx-assets/queries/common_filters.sql' %}
        group by org, course_key, problem_id
    ),
    selected_learners as (
        select
            org,
            course_key,
            problem_id,
            actor_id,
            correct_attempts_by_learner,
            incorrect_attempts_by_learner,
            selected_learner_percent_correct,
            selected_learner_percent_incorrect
        from {{ DBT_PROFILE_TARGET_DATABASE }}.dim_problem_coursewide_avg
        where
            1 = 1
            {% include 'openedx-assets/queries/common_filters.sql' %}
            {% include 'openedx-assets/queries/user_filters.sql' %}
    )
select
    problems.org as org,
    problems.course_key as course_key,
    problems.course_order as course_order,
    problems.problem_link as problem_link,
    problems.graded as graded,
    selected_learners.actor_id as actor_id,
    problems.avg_correct_attempts_coursewide as avg_correct_attempts_coursewide,
    problems.avg_incorrect_attempts_coursewide as avg_incorrect_attempts_coursewide,
    problems.coursewide_percent_correct as coursewide_percent_correct,
    selected_learners.correct_attempts_by_learner as correct_attempts_by_learner,
    selected_learners.incorrect_attempts_by_learner as incorrect_attempts_by_learner,
    selected_learners.selected_learner_percent_correct
    as selected_learner_percent_correct,
    selected_learners.selected_learner_percent_incorrect
    as selected_learner_percent_incorrect
from problems
left join
    selected_learners
    on problems.org = selected_learners.org
    and problems.course_key = selected_learners.course_key
    and problems.problem_id = selected_learners.problem_id
