-- The options of the Competency dashboard's filters (Organization, Course,
-- Competency, Status): one row per competency x course it can show in x status.
-- The courses are those competency_learner_status can have rows for: courses with
-- content tagged with the competency, courses with a course-level status for it,
-- and an empty course for competencies with a competency-level status. Built from
-- tags and statuses only, without learners: listing the options must not run the
-- learner query once per filter.
-- course_key is a column so Aspects' row-level security limits the options to the
-- user's courses. Names leave the query with < and > escaped, as in the datasets
-- the filters apply to: see COMPETENCY_DASHBOARD.html_text.
with
    {% include 'openedx-assets/queries/competency_courses_ctes.sql' %},
    course_competencies as (
        select course_key, tag_id
        from competency_courses
        union distinct
        select course_key, tag_id
        from
            {{ ASPECTS_EVENT_SINK_DATABASE }}.dim_learner_most_recent_competency_course_status final
        union distinct
        select '' as course_key, tag_id
        from
            {{ ASPECTS_EVENT_SINK_DATABASE }}.dim_learner_most_recent_competency_status final
    )

select
    coalesce(
        get_org_from_course_url(cc.course_key),
        get_org_from_ccx_course_url(cc.course_key),
        ''
    ) as org,
    cc.course_key as course_key,
    {{ COMPETENCY_DASHBOARD.html_text("names.course_name") }} as course_name,
    cc.tag_id as tag_id,
    {{ COMPETENCY_DASHBOARD.html_text("c.competency") }} as competency,
    arrayJoin({{ COMPETENCY_DASHBOARD.status_names() }}) as status,
    {{ COMPETENCY_DASHBOARD.status_rank("status") }} as status_rank
from course_competencies as cc
inner join competencies as c on c.tag_id = cc.tag_id
left join
    {{ ASPECTS_EVENT_SINK_DATABASE }}.dim_course_names as names
    on names.course_key = cc.course_key
