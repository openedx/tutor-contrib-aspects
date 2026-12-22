with
    submits as (
        select
            org,
            course_key,
            object_id,
            actor_id,
            interaction_type,
            uniqExactIf(event_id, success) as correct_submits,
            uniqExactIf(event_id, not success) as incorrect_submits
        from {{ ASPECTS_XAPI_DATABASE }}.problem_events
        where
            verb_id = 'https://w3id.org/xapi/acrossx/verbs/evaluated'
            {% include 'openedx-assets/queries/common_filters.sql' %}
        group by org, course_key, object_id, actor_id, interaction_type
    )
select
    response.org as org,
    response.course_key as course_key,
    response.object_id as object_id,
    response.problem_id as problem_id,
    response.problem_link as problem_link,
    response.display_name_with_location as display_name_with_location,
    response.graded as graded,
    response.actor_id as actor_id,
    response.course_order as course_order,
    response.interaction_type as interaction_type,
    response.attempts as attempts,
    response.success as success,
    response.emission_time as emission_time,
    response.responses as responses,
    response.scaled_score as scaled_score,
    submits.correct_submits as correct_submits,
    submits.incorrect_submits as incorrect_submits
from {{ DBT_PROFILE_TARGET_DATABASE }}.dim_learner_last_response response final
left join
    submits
    on response.org = submits.org
    and response.course_key = submits.course_key
    and response.object_id = submits.object_id
    and response.actor_id = submits.actor_id
    and response.interaction_type = submits.interaction_type
where 1 = 1 {% include 'openedx-assets/queries/common_filters.sql' %}
