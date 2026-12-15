-- One row per enrolled learner x live competency criterion (an assessment, i.e. a
-- subsection, assessed for one competency). An assessment that assesses several
-- competencies has one row per competency.
--
-- Two sources, joined per learner and subsection:
-- - criterion_status comes from openedx-core (criterion status sink): Met when core
-- judged a grade of the learner's against the criterion's rule and it passed,
-- Below rule when it judged and it failed. Not available when the learner has a
-- grade above 0 but no status has reached ClickHouse, Not attempted otherwise.
-- `dump_data_to_clickhouse --object student_competency_criterion_status` brings
-- back the statuses core has. A grade written before the criterion existed, or a
-- subsection with no graded points, has none in core until the learner is graded
-- again.
-- A 0 grade with no core status counts as no grade: a forced regrade
-- (compute_grades, an enrollment track change) saves, and emits as xAPI, a 0 grade
-- for every subsection the learner never attempted, while core judges every real
-- attempt, a score of 0 included (Below rule).
-- Core only raises a status, so Met stays even if the grade drops later.
-- - highest_grade / latest_grade come from the xAPI subsection grade statements:
-- the highest and the current grade, over every grade write. Null when the
-- learner has no counted grade.
-- - status is the learner's competency status in the course, derived as in
-- competency_learner_status.
-- - Names (learner, course, competency, assessment) leave the query with < and >
-- escaped: see COMPETENCY_DASHBOARD.html_text.
-- The rule (rule_op, rule_value, rule_label) is the criterion's current effective
-- rule. rule_op is empty and rule_value 0 for rule types other than Grade.
with
    criteria as (
        select
            id as criterion_id,
            tag_id,
            object_id,
            course_key,
            graded_rule_op as rule_op,
            graded_rule_value as rule_value,
            -- round() hides float noise: 0.7 * 100 is 70.00000000000001.
            toString(round(graded_rule_value * 100, 1)) as rule_percent,
            multiIf(
                graded_rule_op = 'gte',
                concat(rule_percent, '% or higher'),
                graded_rule_op = 'lte',
                concat(rule_percent, '% or lower'),
                graded_rule_op = 'eq',
                concat('exactly ', rule_percent, '%'),
                -- Any other rule type, or a Grade op this query does not know.
                rule_type
            ) as rule_label
        from {{ ASPECTS_EVENT_SINK_DATABASE }}.dim_most_recent_competency_criteria final
        where
            archived = 0
            -- Every other read is scoped by criteria: the dashboard filters on
            -- organization and course apply here once.
            {% include 'openedx-assets/queries/competency_course_filters.sql' %}
    ),
    criteria_counts as (
        select tag_id, course_key, count() as assessments_total
        from criteria
        group by tag_id, course_key
    ),
    competencies as ({% include 'openedx-assets/queries/competency_tags.sql' %}),
    assessments as (
        select block_id as object_id, block_name as assessment
        from {{ DBT_PROFILE_TARGET_DATABASE }}.dim_course_blocks
        where block_type = 'subsection' and block_id in (select object_id from criteria)
    ),
    learners as (
        -- Enrollments come from the event sink, not from xAPI: a learner who
        -- enrolled before xAPI collection started has no registered event.
        select org, course_key, actor_id
        from {{ ASPECTS_EVENT_SINK_DATABASE }}.dim_most_recent_course_enrollment
        where
            enrollment_status = 'registered'
            and course_key in (select course_key from criteria)
    ),
    criterion_statuses as (
        select actor_id, criterion_id, status_id
        from
            {{ ASPECTS_EVENT_SINK_DATABASE }}.dim_learner_most_recent_competency_criterion_status final
    ),
    grades as (
        select
            actor_id,
            subsection_block_id as object_id,
            grade_write_count,
            highest_grade,
            latest_grade,
            first_graded_at
        from {{ DBT_PROFILE_TARGET_DATABASE }}.dim_learner_subsection_grades
        where
            -- (org, course_key) lead grading_events' sort key; subsection_block_id
            -- is computed and cannot use it. Take org from the course key, not
            -- from learners: ClickHouse inlines CTEs, so that would aggregate the
            -- enrollments again.
            org in (
                select
                    coalesce(
                        get_org_from_course_url(course_key),
                        get_org_from_ccx_course_url(course_key),
                        ''
                    )
                from criteria
            )
            and course_key in (select course_key from criteria)
            and subsection_block_id in (select object_id from criteria)
    ),
    competency_statuses as (
        select actor_id, tag_id, status_id
        from
            {{ ASPECTS_EVENT_SINK_DATABASE }}.dim_learner_most_recent_competency_status final
    ),
    course_statuses as (
        -- Joined on (actor_id, tag_id, course_key) without group_id: openedx-core
        -- keeps one course-level criteria group per competency and course run
        -- (oel_cbe_criteria_group_one_course_group_per_tag_course, under the tag's
        -- single root).
        select actor_id, tag_id, course_key, status_id
        from
            {{ ASPECTS_EVENT_SINK_DATABASE }}.dim_learner_most_recent_competency_course_status final
        where 1 = 1 {% include 'openedx-assets/queries/competency_course_filters.sql' %}
    )

-- Left joins with no match give 0, '' and the epoch, not NULL: status_id 0 is no
-- status, grade_write_count 0 no grade.
select
    l.org as org,
    c.course_key as course_key,
    {{ COMPETENCY_DASHBOARD.html_text("names.course_name") }} as course_name,
    c.criterion_id as criterion_id,
    c.tag_id as tag_id,
    {{ COMPETENCY_DASHBOARD.html_text("comp.competency") }} as competency,
    {{ COMPETENCY_DASHBOARD.html_text("comp.competency_path") }} as competency_path,
    c.object_id as object_id,
    -- A subsection not yet in dim_course_blocks has no name: show the start of its
    -- block id, so different assessments don't merge into one row or column.
    {{
        COMPETENCY_DASHBOARD.html_text(
            "if(empty(a.assessment), left(splitByChar('@', c.object_id)[-1], 8), a.assessment)"
        )
    }}
    as assessment,
    c.rule_op as rule_op,
    c.rule_value as rule_value,
    c.rule_label as rule_label,
    l.actor_id as actor_id,
    s.status_id != 0 as has_criterion_status,
    g.grade_write_count > 0
    and (has_criterion_status or g.highest_grade > 0) as has_counted_grade,
    if(has_counted_grade, g.highest_grade, null) as highest_grade,
    if(has_counted_grade, g.latest_grade, null) as latest_grade,
    if(has_counted_grade, g.first_graded_at, null) as first_graded_at,
    -- Lower bound of the grade's 10-point bin: 0, 10, ... 90. A perfect grade falls
    -- in the 90 bin, so every bin is 10 points wide.
    if(
        has_counted_grade, toInt64(least(floor(g.highest_grade * 10) * 10, 90)), null
    ) as highest_grade_bin_start,
    multiIf(
        s.status_id = {{ COMPETENCY_DASHBOARD.DEMONSTRATED }},
        'Met',
        s.status_id = {{ COMPETENCY_DASHBOARD.NOT_DEMONSTRATED }},
        'Below rule',
        has_counted_grade,
        'Not available',
        'Not attempted'
    ) as criterion_status,
    criterion_status != 'Not attempted' as attempted,
    criterion_status = 'Met' as met,
    {{
        COMPETENCY_DASHBOARD.shown_status(
            "c.course_key",
            "comp.is_parent",
            "counts.assessments_total",
            "overall.status_id",
            "course.status_id",
        )
    }} as status,
    {% if ASPECTS_ENABLE_PII -%}
        {{ COMPETENCY_DASHBOARD.learner_name("l.actor_id") }} as name,
        users.username as username,
        users.email as email
    {%- else -%}
        -- PII is off: no PII join. name stays, as the stand-in, because cross-filters
        -- on a learner use it.
        {{ COMPETENCY_DASHBOARD.learner_name("l.actor_id", None) }} as name,
        '' as username,
        '' as email
    {%- endif %}
from criteria as c
inner join learners as l on l.course_key = c.course_key
inner join competencies as comp on comp.tag_id = c.tag_id
inner join
    criteria_counts as counts
    on counts.tag_id = c.tag_id
    and counts.course_key = c.course_key
left join assessments as a on a.object_id = c.object_id
left join
    criterion_statuses as s
    on s.actor_id = l.actor_id
    and s.criterion_id = c.criterion_id
left join grades as g on g.actor_id = l.actor_id and g.object_id = c.object_id
left join
    competency_statuses as overall
    on overall.actor_id = l.actor_id
    and overall.tag_id = c.tag_id
left join
    course_statuses as course
    on course.actor_id = l.actor_id
    and course.tag_id = c.tag_id
    and course.course_key = c.course_key
left join
    {{ ASPECTS_EVENT_SINK_DATABASE }}.dim_course_names as names
    on names.course_key = c.course_key
{% if ASPECTS_ENABLE_PII -%}
    left join
        (
            -- Only the enrolled learners of the courses with criteria, not every user
            -- on the platform: the join builds its table from this side.
            select external_user_id, name, username, email
            from {{ DBT_PROFILE_TARGET_DATABASE }}.dim_user_pii
            where external_user_id in (select actor_id from learners)
        ) as users
        on l.actor_id = users.external_user_id
{%- endif %}
