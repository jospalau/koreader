-- The one place for names and links shown on the e-ink footer, the share screen,
-- the phone page and every story card. Everything else reads from here
-- (the phone page gets it through wrapped.json), so a fork only edits this file.
--
-- Loaded with dofile() from the plugin folder, not require(), because KOReader
-- puts every plugin folder on one global package.path and "branding" is too
-- generic a module name to claim globally.
return {
    instagram = "nadareadss",       -- without the leading @
    github = "Noodle-dev08",        -- GitHub user name
    display_name = "",              -- optional footer name; empty = not shown
    -- "Get it for your Kindle" link. The profile for now; switch to the repo
    -- URL once the repository is public.
    project_url = "https://github.com/Noodle-dev08/kindle-wrapped",
}
