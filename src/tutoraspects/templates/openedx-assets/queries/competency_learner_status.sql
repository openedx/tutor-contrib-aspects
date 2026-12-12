-- One row per learner x competency x course: each course that assesses the
-- competency where the learner is enrolled or has a course status. Learners with
-- a competency status but no such course get one row with an empty course.
--
-- Aspects never derives a status that openedx-core doesn't store:
-- - The competency-level status (overall_status_id) is the learner's status from
-- core across courses: Demonstrated, Partially Attempted or Available (no row).
-- Core never stores AttemptedNotDemonstrated per competency, because the learner
-- can still demonstrate it in another course. It is not an output column: it can
-- come from courses the viewer has no access to.
-- - course_status is the learner's status in that row's course, from the
-- course-level criteria group: all four states, Not Demonstrated included.
-- - status is what the charts show: the course status, or the competency-level
-- status where COMPETENCY_DASHBOARD.uses_competency_status says so
-- (tutoraspects/competency_dashboard.py). A learner who demonstrated a competency
-- in one course and not in another shows both statuses, one per course row.
-- - first_status_at and mastered_at follow the status shown. first_attempt_at
-- always uses the row's course for answers and judgements.
-- - Deleted tags and removed content tags stay: the sinks send no deletes.
-- - Names (learner, course, competency) leave the query with < and > escaped:
-- see COMPETENCY_DASHBOARD.html_text.
with
    competencies as ({% include 'openedx-assets/queries/competency_tags.sql' %}),
    competency_ancestors as (
        -- Each competency paired with itself and every ancestor, so content
        -- tagged with a child also counts for its parents. Joined on the value:
        -- core keeps tag values unique per taxonomy, and lineage has no ids.
        select c.tag_id as tag_id, ancestor.tag_id as ancestor_tag_id
        from
            (
                select tag_id, taxonomy_id, ancestor_value
                from competencies array
                join lineage_values as ancestor_value
            ) as c
        inner join
            competencies as ancestor
            on ancestor.taxonomy_id = c.taxonomy_id
            and ancestor.competency = c.ancestor_value
    ),
    tagged_content as (
        -- Content tagged with a competency, or with any of its descendants.
        -- object_tag has the tag's value, not its id.
        select distinct object_tag.object_id as object_id, a.ancestor_tag_id as tag_id
        from
            {{ ASPECTS_EVENT_SINK_DATABASE }}.dim_most_recent_object_tags
            as object_tag final
        inner join
            competencies as c
            on c.taxonomy_id = object_tag.taxonomy
            and c.competency = object_tag._value
        inner join competency_ancestors as a on a.tag_id = c.tag_id
    ),
    competency_courses as (
        -- The course key of a tagged course or block. Also accepts block ids that
        -- embed the whole course key (block-v1:course-v1:Org+Course+Run+type@...),
        -- as xapi-db-load's fake blocks do.
        select distinct
            tag_id,
            if(
                startsWith(object_id, 'course-v1:'),
                object_id,
                concat(
                    'course-v1:',
                    extract(
                        object_id,
                        '^block-v1:(?:course-v1:)?([^+]+[+][^+]+[+][^+]+)[+]type@'
                    )
                )
            ) as course_key
        from tagged_content
        where
            startsWith(object_id, 'course-v1:')
            or match(
                object_id, '^block-v1:(?:course-v1:)?[^+]+[+][^+]+[+][^+]+[+]type@'
            )
    ),
    enrolled_learner_competencies as (
        -- Enrollments come from the event sink, not from xAPI: a learner who
        -- enrolled before xAPI collection started has no registered event.
        select
            enrollment.org as org,
            course.course_key as course_key,
            enrollment.actor_id as actor_id,
            course.tag_id as tag_id
        from
            {{ ASPECTS_EVENT_SINK_DATABASE }}.dim_most_recent_course_enrollment
            as enrollment
        inner join
            competency_courses as course on course.course_key = enrollment.course_key
        where enrollment.enrollment_status = 'registered'
    ),
    competency_statuses as (
        -- Latest status per learner x competency. created is the first status.
        -- openedx-core only raises statuses, so on a Demonstrated row modified is
        -- the mastery date.
        select actor_id, tag_id, status_id, created, modified
        from
            {{ ASPECTS_EVENT_SINK_DATABASE }}.dim_learner_most_recent_competency_status final
    ),
    course_statuses as (
        -- Latest status per learner x competency x course run.
        select actor_id, tag_id, course_key, status_id, created, modified
        from
            {{ ASPECTS_EVENT_SINK_DATABASE }}.dim_learner_most_recent_competency_course_status final
    ),
    live_criteria as (
        select id as criterion_id, tag_id, course_key
        from {{ ASPECTS_EVENT_SINK_DATABASE }}.dim_most_recent_competency_criteria final
        where archived = 0
    ),
    criteria_counts as (
        -- How many live criteria (assessments) each competency has in each course.
        select tag_id, course_key, count() as assessments_total
        from live_criteria
        group by tag_id, course_key
    ),
    learner_criteria as (
        -- Per learner, competency and course: criteria core judged met and not met.
        select
            s.actor_id as actor_id,
            c.tag_id as tag_id,
            c.course_key as course_key,
            countIf(
                s.status_id = {{ COMPETENCY_DASHBOARD.DEMONSTRATED }}
            ) as assessments_met,
            countIf(
                s.status_id = {{ COMPETENCY_DASHBOARD.NOT_DEMONSTRATED }}
            ) as assessments_below,
            -- Core only judges a criterion after a graded attempt, so the first
            -- judgement is an attempt too, even without a problem xAPI statement.
            min(s.created) as first_judged_at
        from
            {{ ASPECTS_EVENT_SINK_DATABASE }}.dim_learner_most_recent_competency_criterion_status
            as s final
        inner join live_criteria as c on c.criterion_id = s.criterion_id
        group by s.actor_id, c.tag_id, c.course_key
    ),
    learner_course_competencies as (
        -- Enrolled courses, plus any course where the learner has a course-level
        -- status, so a status still shows if the enrollment is missing or inactive.
        select org, course_key, actor_id, tag_id
        from enrolled_learner_competencies
        union distinct
        select
            coalesce(
                get_org_from_course_url(course_key),
                get_org_from_ccx_course_url(course_key),
                ''
            ) as org,
            course_key,
            actor_id,
            tag_id
        from course_statuses
    ),
    learner_competencies as (
        select org, course_key, actor_id, tag_id
        from learner_course_competencies
        union distinct
        select '' as org, '' as course_key, actor_id, tag_id
        from competency_statuses
        where
            (actor_id, tag_id)
            not in (select actor_id, tag_id from learner_course_competencies)
    ),
    first_answers as (
        -- First graded answer, per course, on content tagged with the competency:
        -- a problem that is itself tagged, or sits inside a tagged section or
        -- subsection. Only the problem `evaluated` statements count (the learner
        -- submitted an answer and it was scored). Viewing content does not count,
        -- and neither do subsection `earned` statements: a forced regrade emits
        -- those, at 0%, for subsections the learner never attempted.
        select
            events.actor_id as actor_id,
            tagged_content.tag_id as tag_id,
            events.course_key as course_key,
            min(events.emission_time) as first_answered_at
        from
            (
                -- The block id, without any trailing path such as /answer.
                select
                    actor_id,
                    course_key,
                    extract(object_id, '/xblock/([^/]+)') as block_id,
                    emission_time
                from {{ ASPECTS_XAPI_DATABASE }}.grading_events
                where
                    -- course_key leads the table's sort key: read only the courses
                    -- that assess a competency.
                    course_key in (select course_key from competency_courses)
                    and verb_id = 'https://w3id.org/xapi/acrossx/verbs/evaluated'
                    and position(object_id, '/xblock/') > 0
                    and actor_id in (select actor_id from learner_competencies)
            ) as events
        inner join
            (
                select
                    block_id,
                    arrayJoin(
                        [block_id, subsection_block_id, section_block_id]
                    ) as container_id
                from {{ DBT_PROFILE_TARGET_DATABASE }}.dim_course_blocks
            ) as blocks
            on blocks.block_id = events.block_id
        inner join tagged_content on tagged_content.object_id = blocks.container_id
        group by events.actor_id, tagged_content.tag_id, events.course_key
    ),
    learner_rows as (
        -- Left joins with no match give 0, '' and the epoch, not NULL.
        select
            learner.org as org,
            learner.course_key as course_key,
            learner.actor_id as actor_id,
            learner.tag_id as tag_id,
            competency.is_parent as is_parent,
            overall.status_id as overall_status_id,
            course.status_id as course_status_id,
            counts.assessments_total as assessments_total,
            {{
                COMPETENCY_DASHBOARD.uses_competency_status(
                    "learner.course_key",
                    "competency.is_parent",
                    "counts.assessments_total",
                    "overall.status_id",
                )
            }} as uses_competency_status,
            if(
                uses_competency_status, overall.status_id, course.status_id
            ) as status_id,
            if(uses_competency_status, overall.created, course.created) as created,
            if(uses_competency_status, overall.modified, course.modified) as modified
        from learner_competencies as learner
        inner join competencies as competency on competency.tag_id = learner.tag_id
        left join
            competency_statuses as overall
            on overall.actor_id = learner.actor_id
            and overall.tag_id = learner.tag_id
        left join
            course_statuses as course
            on course.actor_id = learner.actor_id
            and course.tag_id = learner.tag_id
            and course.course_key = learner.course_key
        left join
            criteria_counts as counts
            on counts.tag_id = learner.tag_id
            and counts.course_key = learner.course_key
    )

select
    lr.org as org,
    lr.course_key as course_key,
    {{ COMPETENCY_DASHBOARD.html_text("names.course_name") }} as course_name,
    lr.actor_id as actor_id,
    lr.tag_id as tag_id,
    {{ COMPETENCY_DASHBOARD.html_text("c.competency") }} as competency,
    {{ COMPETENCY_DASHBOARD.html_text("c.competency_path") }} as competency_path,
    lr.is_parent as is_parent,
    c.taxonomy_id as taxonomy_id,
    {{ COMPETENCY_DASHBOARD.status_label("lr.course_status_id") }} as course_status,
    {{ COMPETENCY_DASHBOARD.status_label("lr.status_id") }} as status,
    {{ COMPETENCY_DASHBOARD.status_rank("status") }} as status_rank,
    if(lr.status_id = 0, null, lr.created) as first_status_at,
    if(
        lr.status_id = {{ COMPETENCY_DASHBOARD.DEMONSTRATED }}, lr.modified, null
    ) as mastered_at,
    -- The earliest of: first graded answer, first criterion judgement, first
    -- status. arrayMin skips the NULLs.
    arrayMin(
        [
            nullIf(toDateTime64(answers.first_answered_at, 6), toDateTime64(0, 6)),
            nullIf(toDateTime64(criteria.first_judged_at, 6), toDateTime64(0, 6)),
            toDateTime64(first_status_at, 6)
        ]
    ) as first_attempt_at,
    dateDiff('second', first_attempt_at, mastered_at) as time_to_mastery_seconds,
    -- Assessment Snapshot: the competency's assessments in this course, and how
    -- many of them core judged met or below rule for the learner. Rows without a
    -- course, and competencies with no assessments of their own in the course
    -- (a parent assessed only through its sub-competencies), have none.
    lr.assessments_total as assessments_total,
    criteria.assessments_met as assessments_met,
    criteria.assessments_below as assessments_below,
    {{ COMPETENCY_DASHBOARD.learner_name("lr.actor_id") }} as name,
    users.username as username,
    users.email as email
from learner_rows as lr
inner join competencies as c on c.tag_id = lr.tag_id
left join
    first_answers as answers
    on answers.actor_id = lr.actor_id
    and answers.tag_id = lr.tag_id
    and answers.course_key = lr.course_key
left join
    learner_criteria as criteria
    on criteria.actor_id = lr.actor_id
    and criteria.tag_id = lr.tag_id
    and criteria.course_key = lr.course_key
left join
    {{ ASPECTS_EVENT_SINK_DATABASE }}.dim_course_names as names
    on names.course_key = lr.course_key
left join
    {{ DBT_PROFILE_TARGET_DATABASE }}.dim_user_pii as users
    on lr.actor_id = toString(users.external_user_id)
