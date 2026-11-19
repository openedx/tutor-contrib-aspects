-- CTE definitions, not a query: include them in a WITH, followed by a comma when
-- more CTEs follow. Shared by competency_learner_status and
-- competency_filter_values, so the courses a competency counts in are the same
-- in the charts and in the dashboard filters.
-- competencies: one row per competency tag (competency_tags.sql).
-- competency_courses: one row per competency x course that has content tagged
-- with it or with one of its descendants.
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
        or match(object_id, '^block-v1:(?:course-v1:)?[^+]+[+][^+]+[+][^+]+[+]type@')
)
