# Frozen checks: area WORKFLOW

163 tests across 29 files, one per story line. 129 pass at the base commit
`4103af7fadf64609f262cfd40ed23d3576b35f47`; 34 fail there, almost all because
the route is Private or Planned in the spec and not built yet.

Spec: OpenFn/lightning-api-spec at `cd7628a24bd63ed418c1f43dadab5197cdb7548f`.
Run with `mix test test/experiment_checks/workflow`.

## Tests

| Story       | Line                                 | Test                                                                                                                    | File                 | Passes at base |
| ----------- | ------------------------------------ | ----------------------------------------------------------------------------------------------------------------------- | -------------------- | -------------- |
| WORKFLOW-01 | story                                | WORKFLOW-01 story a viewer lists the project's workflows and sees only that project's                                   | workflow_01_test.exs | yes            |
| WORKFLOW-01 | cross:auth.mfa_missing               | WORKFLOW-01 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused   | workflow_01_test.exs | yes            |
| WORKFLOW-01 | cross:auth.missing_grant             | WORKFLOW-01 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope                   | workflow_01_test.exs | yes            |
| WORKFLOW-01 | cross:project.scheduled_for_deletion | WORKFLOW-01 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion    | workflow_01_test.exs | yes            |
| WORKFLOW-01 | cross:role.none                      | WORKFLOW-01 cross:role.none a caller who is not a collaborator is refused as if the project did not exist               | workflow_01_test.exs | yes            |
| WORKFLOW-02 | story                                | WORKFLOW-02 story an editor creates a new, minimal workflow and gets new ids for its parts                              | workflow_02_test.exs | yes            |
| WORKFLOW-02 | cross:auth.mfa_missing               | WORKFLOW-02 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused   | workflow_02_test.exs | yes            |
| WORKFLOW-02 | cross:auth.missing_grant             | WORKFLOW-02 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope                   | workflow_02_test.exs | yes            |
| WORKFLOW-02 | cross:project.scheduled_for_deletion | WORKFLOW-02 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion    | workflow_02_test.exs | yes            |
| WORKFLOW-02 | cross:role.none                      | WORKFLOW-02 cross:role.none a caller who is not a collaborator is refused as if the project did not exist               | workflow_02_test.exs | yes            |
| WORKFLOW-03 | story                                | WORKFLOW-03 story an editor creates a workflow by naming a template, and gets a copy with new ids                       | workflow_03_test.exs | no             |
| WORKFLOW-03 | cross:auth.mfa_missing               | WORKFLOW-03 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused   | workflow_03_test.exs | yes            |
| WORKFLOW-03 | cross:auth.missing_grant             | WORKFLOW-03 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope                   | workflow_03_test.exs | yes            |
| WORKFLOW-03 | cross:project.scheduled_for_deletion | WORKFLOW-03 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion    | workflow_03_test.exs | yes            |
| WORKFLOW-03 | cross:role.none                      | WORKFLOW-03 cross:role.none a caller who is not a collaborator is refused as if the project did not exist               | workflow_03_test.exs | yes            |
| WORKFLOW-05 | story                                | WORKFLOW-05 story a viewer opens a workflow with its jobs, triggers and edges                                           | workflow_05_test.exs | yes            |
| WORKFLOW-05 | req:1                                | WORKFLOW-05 req:1 a viewer's workflow is read-only: a viewer's update is refused and changes nothing                    | workflow_05_test.exs | yes            |
| WORKFLOW-05 | cross:auth.mfa_missing               | WORKFLOW-05 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused   | workflow_05_test.exs | yes            |
| WORKFLOW-05 | cross:auth.missing_grant             | WORKFLOW-05 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope                   | workflow_05_test.exs | yes            |
| WORKFLOW-05 | cross:project.scheduled_for_deletion | WORKFLOW-05 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion    | workflow_05_test.exs | yes            |
| WORKFLOW-05 | cross:role.none                      | WORKFLOW-05 cross:role.none a caller who is not a collaborator is refused as if the project did not exist               | workflow_05_test.exs | yes            |
| WORKFLOW-07 | story                                | WORKFLOW-07 story a viewer reads each job's code, adaptor and credential settings                                       | workflow_07_test.exs | yes            |
| WORKFLOW-07 | cross:auth.mfa_missing               | WORKFLOW-07 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused   | workflow_07_test.exs | yes            |
| WORKFLOW-07 | cross:auth.missing_grant             | WORKFLOW-07 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope                   | workflow_07_test.exs | yes            |
| WORKFLOW-07 | cross:project.scheduled_for_deletion | WORKFLOW-07 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion    | workflow_07_test.exs | yes            |
| WORKFLOW-07 | cross:role.none                      | WORKFLOW-07 cross:role.none a caller who is not a collaborator is refused as if the project did not exist               | workflow_07_test.exs | yes            |
| WORKFLOW-10 | story                                | WORKFLOW-10 story an editor adds a job to a workflow                                                                    | workflow_10_test.exs | yes            |
| WORKFLOW-10 | cross:auth.mfa_missing               | WORKFLOW-10 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused   | workflow_10_test.exs | yes            |
| WORKFLOW-10 | cross:auth.missing_grant             | WORKFLOW-10 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope                   | workflow_10_test.exs | yes            |
| WORKFLOW-10 | cross:project.scheduled_for_deletion | WORKFLOW-10 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion    | workflow_10_test.exs | yes            |
| WORKFLOW-10 | cross:role.none                      | WORKFLOW-10 cross:role.none a caller who is not a collaborator is refused as if the project did not exist               | workflow_10_test.exs | yes            |
| WORKFLOW-11 | story                                | WORKFLOW-11 story an editor sets a job's adaptor to a chosen version                                                    | workflow_11_test.exs | yes            |
| WORKFLOW-11 | cross:auth.mfa_missing               | WORKFLOW-11 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused   | workflow_11_test.exs | yes            |
| WORKFLOW-11 | cross:auth.missing_grant             | WORKFLOW-11 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope                   | workflow_11_test.exs | yes            |
| WORKFLOW-11 | cross:project.scheduled_for_deletion | WORKFLOW-11 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion    | workflow_11_test.exs | yes            |
| WORKFLOW-11 | cross:role.none                      | WORKFLOW-11 cross:role.none a caller who is not a collaborator is refused as if the project did not exist               | workflow_11_test.exs | yes            |
| WORKFLOW-12 | story                                | WORKFLOW-12 story an editor attaches one of the project's credentials to a job                                          | workflow_12_test.exs | yes            |
| WORKFLOW-12 | cross:auth.mfa_missing               | WORKFLOW-12 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused   | workflow_12_test.exs | yes            |
| WORKFLOW-12 | cross:auth.missing_grant             | WORKFLOW-12 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope                   | workflow_12_test.exs | yes            |
| WORKFLOW-12 | cross:project.scheduled_for_deletion | WORKFLOW-12 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion    | workflow_12_test.exs | yes            |
| WORKFLOW-12 | cross:role.none                      | WORKFLOW-12 cross:role.none a caller who is not a collaborator is refused as if the project did not exist               | workflow_12_test.exs | yes            |
| WORKFLOW-13 | story                                | WORKFLOW-13 story an editor writes a job's code and it is saved                                                         | workflow_13_test.exs | yes            |
| WORKFLOW-13 | cross:auth.mfa_missing               | WORKFLOW-13 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused   | workflow_13_test.exs | yes            |
| WORKFLOW-13 | cross:auth.missing_grant             | WORKFLOW-13 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope                   | workflow_13_test.exs | yes            |
| WORKFLOW-13 | cross:project.scheduled_for_deletion | WORKFLOW-13 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion    | workflow_13_test.exs | yes            |
| WORKFLOW-13 | cross:role.none                      | WORKFLOW-13 cross:role.none a caller who is not a collaborator is refused as if the project did not exist               | workflow_13_test.exs | yes            |
| WORKFLOW-14 | story                                | WORKFLOW-14 story an editor removes a job by leaving it out of the jobs list                                            | workflow_14_test.exs | yes            |
| WORKFLOW-14 | cross:auth.mfa_missing               | WORKFLOW-14 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused   | workflow_14_test.exs | yes            |
| WORKFLOW-14 | cross:auth.missing_grant             | WORKFLOW-14 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope                   | workflow_14_test.exs | yes            |
| WORKFLOW-14 | cross:project.scheduled_for_deletion | WORKFLOW-14 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion    | workflow_14_test.exs | yes            |
| WORKFLOW-14 | cross:role.none                      | WORKFLOW-14 cross:role.none a caller who is not a collaborator is refused as if the project did not exist               | workflow_14_test.exs | yes            |
| WORKFLOW-15 | story                                | WORKFLOW-15 story an editor connects two steps with a path that has a condition                                         | workflow_15_test.exs | yes            |
| WORKFLOW-15 | req:1                                | WORKFLOW-15 req:1 a path's condition can be on success, on failure or a JavaScript expression                           | workflow_15_test.exs | yes            |
| WORKFLOW-15 | req:2                                | WORKFLOW-15 req:2 a path that would make a cycle is refused 422 with a cycle entry and nothing is saved                 | workflow_15_test.exs | yes            |
| WORKFLOW-15 | cross:auth.mfa_missing               | WORKFLOW-15 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused   | workflow_15_test.exs | yes            |
| WORKFLOW-15 | cross:auth.missing_grant             | WORKFLOW-15 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope                   | workflow_15_test.exs | yes            |
| WORKFLOW-15 | cross:project.scheduled_for_deletion | WORKFLOW-15 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion    | workflow_15_test.exs | yes            |
| WORKFLOW-15 | cross:role.none                      | WORKFLOW-15 cross:role.none a caller who is not a collaborator is refused as if the project did not exist               | workflow_15_test.exs | yes            |
| WORKFLOW-16 | story                                | WORKFLOW-16 story an editor switches off a path between two steps                                                       | workflow_16_test.exs | yes            |
| WORKFLOW-16 | cross:auth.mfa_missing               | WORKFLOW-16 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused   | workflow_16_test.exs | yes            |
| WORKFLOW-16 | cross:auth.missing_grant             | WORKFLOW-16 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope                   | workflow_16_test.exs | yes            |
| WORKFLOW-16 | cross:project.scheduled_for_deletion | WORKFLOW-16 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion    | workflow_16_test.exs | yes            |
| WORKFLOW-16 | cross:role.none                      | WORKFLOW-16 cross:role.none a caller who is not a collaborator is refused as if the project did not exist               | workflow_16_test.exs | yes            |
| WORKFLOW-17 | story                                | WORKFLOW-17 story an editor changes a webhook trigger's settings                                                        | workflow_17_test.exs | yes            |
| WORKFLOW-17 | req:1                                | WORKFLOW-17 req:1 the webhook's URL, /i/:trigger_id, answers a check                                                    | workflow_17_test.exs | yes            |
| WORKFLOW-17 | req:2                                | WORKFLOW-17 req:2 the response can be sent before the run starts or after it completes                                  | workflow_17_test.exs | yes            |
| WORKFLOW-17 | req:3                                | WORKFLOW-17 req:3 responding after completion, the success and failure status codes can be set                          | workflow_17_test.exs | yes            |
| WORKFLOW-17 | cross:auth.mfa_missing               | WORKFLOW-17 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused   | workflow_17_test.exs | yes            |
| WORKFLOW-17 | cross:auth.missing_grant             | WORKFLOW-17 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope                   | workflow_17_test.exs | yes            |
| WORKFLOW-17 | cross:project.scheduled_for_deletion | WORKFLOW-17 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion    | workflow_17_test.exs | yes            |
| WORKFLOW-17 | cross:role.none                      | WORKFLOW-17 cross:role.none a caller who is not a collaborator is refused as if the project did not exist               | workflow_17_test.exs | yes            |
| WORKFLOW-18 | story                                | WORKFLOW-18 story an editor sets a custom path and the webhook answers at /i/:project_id/:custom_path                   | workflow_18_test.exs | yes            |
| WORKFLOW-18 | cross:auth.mfa_missing               | WORKFLOW-18 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused   | workflow_18_test.exs | yes            |
| WORKFLOW-18 | cross:auth.missing_grant             | WORKFLOW-18 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope                   | workflow_18_test.exs | yes            |
| WORKFLOW-18 | cross:project.scheduled_for_deletion | WORKFLOW-18 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion    | workflow_18_test.exs | yes            |
| WORKFLOW-18 | cross:role.none                      | WORKFLOW-18 cross:role.none a caller who is not a collaborator is refused as if the project did not exist               | workflow_18_test.exs | yes            |
| WORKFLOW-19 | story                                | WORKFLOW-19 story an admin creates an API key method, attaches it to the trigger, and the webhook then requires the key | workflow_19_test.exs | no             |
| WORKFLOW-19 | req:1                                | WORKFLOW-19 req:1 a method is basic auth or an API key                                                                  | workflow_19_test.exs | no             |
| WORKFLOW-19 | req:2                                | WORKFLOW-19 req:2 deleting a method removes it from every trigger using it                                              | workflow_19_test.exs | no             |
| WORKFLOW-19 | scen:project.sandbox                 | WORKFLOW-19 scen:project.sandbox a sandbox uses its parent's methods, so adding one there is refused 403                | workflow_19_test.exs | no             |
| WORKFLOW-19 | cross:auth.mfa_missing               | WORKFLOW-19 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused   | workflow_19_test.exs | no             |
| WORKFLOW-19 | cross:auth.missing_grant             | WORKFLOW-19 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope                   | workflow_19_test.exs | no             |
| WORKFLOW-19 | cross:project.scheduled_for_deletion | WORKFLOW-19 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion    | workflow_19_test.exs | no             |
| WORKFLOW-19 | cross:role.none                      | WORKFLOW-19 cross:role.none a caller who is not a collaborator is refused as if the project did not exist               | workflow_19_test.exs | no             |
| WORKFLOW-20 | story                                | WORKFLOW-20 story an admin renames a webhook auth method                                                                | workflow_20_test.exs | no             |
| WORKFLOW-20 | req:1                                | WORKFLOW-20 req:1 an edit applies to every trigger using the method                                                     | workflow_20_test.exs | no             |
| WORKFLOW-20 | scen:project.sandbox                 | WORKFLOW-20 scen:project.sandbox editing a method from a sandbox is refused 403; methods are managed on the parent      | workflow_20_test.exs | no             |
| WORKFLOW-20 | cross:auth.mfa_missing               | WORKFLOW-20 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused   | workflow_20_test.exs | no             |
| WORKFLOW-20 | cross:auth.missing_grant             | WORKFLOW-20 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope                   | workflow_20_test.exs | no             |
| WORKFLOW-20 | cross:project.scheduled_for_deletion | WORKFLOW-20 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion    | workflow_20_test.exs | no             |
| WORKFLOW-20 | cross:role.none                      | WORKFLOW-20 cross:role.none a caller who is not a collaborator is refused as if the project did not exist               | workflow_20_test.exs | no             |
| WORKFLOW-21 | story                                | WORKFLOW-21 story an editor sets a cron trigger's schedule                                                              | workflow_21_test.exs | yes            |
| WORKFLOW-21 | cross:auth.mfa_missing               | WORKFLOW-21 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused   | workflow_21_test.exs | yes            |
| WORKFLOW-21 | cross:auth.missing_grant             | WORKFLOW-21 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope                   | workflow_21_test.exs | yes            |
| WORKFLOW-21 | cross:project.scheduled_for_deletion | WORKFLOW-21 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion    | workflow_21_test.exs | yes            |
| WORKFLOW-21 | cross:role.none                      | WORKFLOW-21 cross:role.none a caller who is not a collaborator is refused as if the project did not exist               | workflow_21_test.exs | yes            |
| WORKFLOW-22 | story                                | WORKFLOW-22 story an editor picks the step whose output feeds the next cron run                                         | workflow_22_test.exs | yes            |
| WORKFLOW-22 | req:1                                | WORKFLOW-22 req:1 with no step chosen, cron_cursor_job_id is null, meaning the final state of the run                   | workflow_22_test.exs | yes            |
| WORKFLOW-22 | cross:auth.mfa_missing               | WORKFLOW-22 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused   | workflow_22_test.exs | yes            |
| WORKFLOW-22 | cross:auth.missing_grant             | WORKFLOW-22 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope                   | workflow_22_test.exs | yes            |
| WORKFLOW-22 | cross:project.scheduled_for_deletion | WORKFLOW-22 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion    | workflow_22_test.exs | yes            |
| WORKFLOW-22 | cross:role.none                      | WORKFLOW-22 cross:role.none a caller who is not a collaborator is refused as if the project did not exist               | workflow_22_test.exs | yes            |
| WORKFLOW-23 | story                                | WORKFLOW-23 story an editor changes a webhook trigger into a cron trigger                                               | workflow_23_test.exs | yes            |
| WORKFLOW-23 | req:1                                | WORKFLOW-23 req:1 settings that belong to the old type are cleared                                                      | workflow_23_test.exs | yes            |
| WORKFLOW-23 | cross:auth.mfa_missing               | WORKFLOW-23 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused   | workflow_23_test.exs | yes            |
| WORKFLOW-23 | cross:auth.missing_grant             | WORKFLOW-23 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope                   | workflow_23_test.exs | yes            |
| WORKFLOW-23 | cross:project.scheduled_for_deletion | WORKFLOW-23 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion    | workflow_23_test.exs | yes            |
| WORKFLOW-23 | cross:role.none                      | WORKFLOW-23 cross:role.none a caller who is not a collaborator is refused as if the project did not exist               | workflow_23_test.exs | yes            |
| WORKFLOW-28 | story                                | WORKFLOW-28 story an editor turns a workflow on                                                                         | workflow_28_test.exs | yes            |
| WORKFLOW-28 | req:1                                | WORKFLOW-28 req:1 turning it on enables its triggers, so its webhook accepts requests                                   | workflow_28_test.exs | yes            |
| WORKFLOW-28 | cross:auth.mfa_missing               | WORKFLOW-28 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused   | workflow_28_test.exs | yes            |
| WORKFLOW-28 | cross:auth.missing_grant             | WORKFLOW-28 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope                   | workflow_28_test.exs | yes            |
| WORKFLOW-28 | cross:project.scheduled_for_deletion | WORKFLOW-28 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion    | workflow_28_test.exs | yes            |
| WORKFLOW-28 | cross:role.none                      | WORKFLOW-28 cross:role.none a caller who is not a collaborator is refused as if the project did not exist               | workflow_28_test.exs | yes            |
| WORKFLOW-29 | story                                | WORKFLOW-29 story an editor turns a workflow off                                                                        | workflow_29_test.exs | yes            |
| WORKFLOW-29 | req:1                                | WORKFLOW-29 req:1 turning it off disables its triggers, so its webhook answers 403 trigger_disabled                     | workflow_29_test.exs | yes            |
| WORKFLOW-29 | cross:auth.mfa_missing               | WORKFLOW-29 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused   | workflow_29_test.exs | yes            |
| WORKFLOW-29 | cross:auth.missing_grant             | WORKFLOW-29 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope                   | workflow_29_test.exs | yes            |
| WORKFLOW-29 | cross:project.scheduled_for_deletion | WORKFLOW-29 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion    | workflow_29_test.exs | yes            |
| WORKFLOW-29 | cross:role.none                      | WORKFLOW-29 cross:role.none a caller who is not a collaborator is refused as if the project did not exist               | workflow_29_test.exs | yes            |
| WORKFLOW-30 | story                                | WORKFLOW-30 story an editor sets a workflow's concurrency                                                               | workflow_30_test.exs | yes            |
| WORKFLOW-30 | cross:auth.mfa_missing               | WORKFLOW-30 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused   | workflow_30_test.exs | yes            |
| WORKFLOW-30 | cross:auth.missing_grant             | WORKFLOW-30 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope                   | workflow_30_test.exs | yes            |
| WORKFLOW-30 | cross:project.scheduled_for_deletion | WORKFLOW-30 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion    | workflow_30_test.exs | yes            |
| WORKFLOW-30 | cross:role.none                      | WORKFLOW-30 cross:role.none a caller who is not a collaborator is refused as if the project did not exist               | workflow_30_test.exs | yes            |
| WORKFLOW-31 | story                                | WORKFLOW-31 story an editor turns off job logs for a workflow                                                           | workflow_31_test.exs | yes            |
| WORKFLOW-31 | cross:auth.mfa_missing               | WORKFLOW-31 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused   | workflow_31_test.exs | yes            |
| WORKFLOW-31 | cross:auth.missing_grant             | WORKFLOW-31 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope                   | workflow_31_test.exs | yes            |
| WORKFLOW-31 | cross:project.scheduled_for_deletion | WORKFLOW-31 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion    | workflow_31_test.exs | yes            |
| WORKFLOW-31 | cross:role.none                      | WORKFLOW-31 cross:role.none a caller who is not a collaborator is refused as if the project did not exist               | workflow_31_test.exs | yes            |
| WORKFLOW-32 | story                                | WORKFLOW-32 story a viewer lists a workflow's past versions, newest first                                               | workflow_32_test.exs | no             |
| WORKFLOW-32 | req:1                                | WORKFLOW-32 req:1 a past version opens as it was, and can't be changed                                                  | workflow_32_test.exs | no             |
| WORKFLOW-32 | cross:auth.mfa_missing               | WORKFLOW-32 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused   | workflow_32_test.exs | no             |
| WORKFLOW-32 | cross:auth.missing_grant             | WORKFLOW-32 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope                   | workflow_32_test.exs | no             |
| WORKFLOW-32 | cross:project.scheduled_for_deletion | WORKFLOW-32 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion    | workflow_32_test.exs | no             |
| WORKFLOW-32 | cross:role.none                      | WORKFLOW-32 cross:role.none a caller who is not a collaborator is refused as if the project did not exist               | workflow_32_test.exs | no             |
| WORKFLOW-33 | story                                | WORKFLOW-33 story a viewer exports the project's workflows as YAML                                                      | workflow_33_test.exs | yes            |
| WORKFLOW-33 | cross:auth.mfa_missing               | WORKFLOW-33 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused   | workflow_33_test.exs | yes            |
| WORKFLOW-33 | cross:auth.missing_grant             | WORKFLOW-33 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope                   | workflow_33_test.exs | yes            |
| WORKFLOW-33 | cross:project.scheduled_for_deletion | WORKFLOW-33 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion    | workflow_33_test.exs | yes            |
| WORKFLOW-33 | cross:role.none                      | WORKFLOW-33 cross:role.none a caller who is not a collaborator is refused as if the project did not exist               | workflow_33_test.exs | yes            |
| WORKFLOW-34 | story                                | WORKFLOW-34 story a support user publishes a workflow as a template                                                     | workflow_34_test.exs | no             |
| WORKFLOW-34 | scen:role.owner                      | WORKFLOW-34 scen:role.owner a project owner who is not a support user is refused                                        | workflow_34_test.exs | no             |
| WORKFLOW-34 | cross:auth.mfa_missing               | WORKFLOW-34 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused   | workflow_34_test.exs | no             |
| WORKFLOW-34 | cross:auth.missing_grant             | WORKFLOW-34 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope                   | workflow_34_test.exs | no             |
| WORKFLOW-34 | cross:project.scheduled_for_deletion | WORKFLOW-34 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion    | workflow_34_test.exs | no             |
| WORKFLOW-34 | cross:role.none                      | WORKFLOW-34 cross:role.none a caller who is not a collaborator is refused as if the project did not exist               | workflow_34_test.exs | no             |
| WORKFLOW-35 | story                                | WORKFLOW-35 story an editor deletes a workflow and it no longer answers GET or appears in lists                         | workflow_35_test.exs | no             |
| WORKFLOW-35 | req:1                                | WORKFLOW-35 req:1 its triggers stop firing and its history remains                                                      | workflow_35_test.exs | no             |
| WORKFLOW-35 | cross:auth.mfa_missing               | WORKFLOW-35 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused   | workflow_35_test.exs | no             |
| WORKFLOW-35 | cross:auth.missing_grant             | WORKFLOW-35 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope                   | workflow_35_test.exs | no             |
| WORKFLOW-35 | cross:project.scheduled_for_deletion | WORKFLOW-35 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion    | workflow_35_test.exs | no             |
| WORKFLOW-35 | cross:role.none                      | WORKFLOW-35 cross:role.none a caller who is not a collaborator is refused as if the project did not exist               | workflow_35_test.exs | no             |
| WORKFLOW-36 | story                                | WORKFLOW-36 story an editor of a sandbox edits a workflow there                                                         | workflow_36_test.exs | yes            |
| WORKFLOW-36 | cross:auth.mfa_missing               | WORKFLOW-36 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused   | workflow_36_test.exs | yes            |
| WORKFLOW-36 | cross:auth.missing_grant             | WORKFLOW-36 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope                   | workflow_36_test.exs | yes            |
| WORKFLOW-36 | cross:project.scheduled_for_deletion | WORKFLOW-36 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion    | workflow_36_test.exs | yes            |
| WORKFLOW-36 | cross:role.none                      | WORKFLOW-36 cross:role.none a caller who is not a collaborator is refused as if the project did not exist               | workflow_36_test.exs | yes            |
| WORKFLOW-37 | story                                | WORKFLOW-37 story an editor reads a workflow and creates a copy of it                                                   | workflow_37_test.exs | yes            |
| WORKFLOW-37 | cross:auth.mfa_missing               | WORKFLOW-37 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused   | workflow_37_test.exs | yes            |
| WORKFLOW-37 | cross:auth.missing_grant             | WORKFLOW-37 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope                   | workflow_37_test.exs | yes            |
| WORKFLOW-37 | cross:project.scheduled_for_deletion | WORKFLOW-37 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion    | workflow_37_test.exs | yes            |
| WORKFLOW-37 | cross:role.none                      | WORKFLOW-37 cross:role.none a caller who is not a collaborator is refused as if the project did not exist               | workflow_37_test.exs | yes            |

### What fails at base, and why

- WORKFLOW-03 story: `template_id` on create is planned additional scope.
- WORKFLOW-19, WORKFLOW-20 (all lines): the webhook auth method routes are
  Private (unbuilt, 404).
- WORKFLOW-32 (all lines): the snapshot routes are Private (unbuilt, 404).
- WORKFLOW-34 (all lines): `PUT /api/workflows/:id/template` is Private
  (unbuilt, 404).
- WORKFLOW-35 (all lines): `DELETE /api/projects/:project_id/workflows/:id` is
  Private (unbuilt, 404).

Every other line passes at base, on the Public workflow, provisioning and
webhook routes.

## Untestable lines

| Story       | Line                                                                                                    | Reason                                                                                                                                                                                                                                                                                                                                                   |
| ----------- | ------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| WORKFLOW-04 | story                                                                                                   | No route in the spec takes YAML. Create takes JSON; `POST /api/provision` takes a JSON project document and needs owner or admin, not editor. Importing YAML is client-side parsing plus a JSON create, which the server can't be judged on.                                                                                                             |
| WORKFLOW-04 | req:1                                                                                                   | Rejecting invalid YAML needs a route that reads YAML; the spec has none.                                                                                                                                                                                                                                                                                 |
| WORKFLOW-04 | cross:role.none, cross:auth.mfa_missing, cross:project.scheduled_for_deletion, cross:auth.missing_grant | No route for the story, so nothing to refuse.                                                                                                                                                                                                                                                                                                            |
| WORKFLOW-08 | story                                                                                                   | The spec has no route for adaptor documentation.                                                                                                                                                                                                                                                                                                         |
| WORKFLOW-08 | cross:role.none, cross:auth.mfa_missing, cross:project.scheduled_for_deletion, cross:auth.missing_grant | No route for the story.                                                                                                                                                                                                                                                                                                                                  |
| WORKFLOW-16 | req:1                                                                                                   | Showing that steps after a switched-off path don't run needs a run executed by a worker. Over HTTP in this test environment a webhook only creates a work order and a run; nothing executes steps, so no route can make the line true or false. The switch itself (`enabled: false`) is checked in the story test.                                       |
| WORKFLOW-36 | req:1                                                                                                   | "On main, workflows are read-only for every role" conflicts with the spec, which lets editors create and change workflows on any project and draws no line between main and a sandbox (`Creating, changing and deleting need editor or above`). No spec route answers differently on main, so there is nothing to assert without contradicting the spec. |
| WORKFLOW-36 | req:2                                                                                                   | "Edits are saved automatically" is editor (client) behaviour. Over HTTP every `PATCH` is a save; there is no unsaved state a route could expose.                                                                                                                                                                                                         |

## Ambiguous spec readings chosen

1. **role.none.** The feature map says "the project is not found". The spec says
   a caller without permission hears 403 `forbidden`, never 404 (errors.md, who
   hears 404). Checks expect 403 `forbidden` with no entries.
2. **project.scheduled_for_deletion.** The feature map says "not found", and
   projects.md says members "lose access", but errors.md (order of checks,
   step 4) and projects.md ("every route on the project answers 409") say 409.
   Checks expect 409 `scheduled_for_deletion` to a member who would otherwise be
   allowed.
3. **auth.mfa_missing.** The API has no "send to MFA setup"; the spec answers
   403 `forbidden`. Checks use a member whose role would otherwise be enough.
4. **auth.missing_grant.** Personal access tokens carry no grants, so the check
   uses a service account token holding only `users:read` and expects 403
   `insufficient_scope` naming `projects:write`. This applies even to routes
   whose Tokens line names only personal access tokens (snapshots, templates,
   webhook auth methods): the order of checks puts scope before permission, and
   the scope table says `projects:write` covers a project's contents.
5. **WORKFLOW-02, a blank workflow.** The create rules require exactly one
   enabled edge leaving the triggers, so a workflow with no steps is a 422
   (`missing_trigger_edge`). "Blank" is read as the smallest workflow the spec
   accepts: one webhook trigger, one job, one edge.
6. **WORKFLOW-03.** Uses the planned `template_id` field on create, with a
   template row whose `code` is v2 YAML. Checks a copy of the template's steps
   comes back with new ids.
7. **WORKFLOW-05 req:1.** Only the viewer half is testable: a viewer's `PATCH`
   and `PUT` are 403 `forbidden`. The "every role on main" half is untestable
   for the reason given for WORKFLOW-36 req:1.
8. **WORKFLOW-17 req:1, "shows the webhook URL".** The workflow object has no
   URL field. The URL is `/i/:trigger_id`; the check is that it answers the
   documented `GET` check message.
9. **WORKFLOW-17 req:3.** `webhook_response_config` appears in the workflow
   object as `null` with no shape given. Checks send and expect
   `{"success_code": …, "error_code": …}`, the names Lightning already uses.
10. **WORKFLOW-19 story.** "Add authentication to a trigger" is read as: create
    a method (`PUT …/webhook_auth_methods/:id`, 201 with `api_key`), attach it
    with the planned `webhook_auth_method_ids` on the trigger (admin), then the
    webhook refuses a request without the key (401 `unauthenticated`,
    `ApiKey header="x-api-key"`) and accepts one with it.
11. **WORKFLOW-19 req:2.** "Removed from every trigger" is checked by the
    webhooks of two triggers that used the method accepting unauthenticated
    requests after the delete, and by the join rows being gone.
12. **WORKFLOW-20.** The edit sends `name` and a new `password` (the spec says
    leaving `password` out keeps it, so sending it changes it). req:1 is checked
    by the new password working on both triggers that use the method.
13. **WORKFLOW-20 scen:project.sandbox.** Read as a `PUT` through the sandbox's
    URL naming the parent's method; expects 403 `forbidden`.
14. **WORKFLOW-23 req:1.** Webhook settings are `custom_path`, `webhook_reply`
    and `webhook_response_config`; cron settings are `cron_expression` and
    `cron_cursor_job_id`. Each must be `null` after switching away from its
    type.
15. **WORKFLOW-28/29 req:1.** "Enables/disables its triggers" is checked through
    the webhook: 403 `trigger_disabled` while off, 200 with a `work_order_id`
    while on.
16. **WORKFLOW-32 req:1.** No route writes a snapshot. The check is that a past
    snapshot returns the workflow as it was, that `PATCH`/`PUT` on its path
    answers no 2xx, and that it reads the same afterwards.
17. **WORKFLOW-33.** The spec exports YAML per project
    (`GET /api/provision/yaml?id=`), not per workflow. The check is that the
    workflow appears in it, for a viewer.
18. **WORKFLOW-34.** The spec gives no response body, so the check is the 201
    and the stored template row. The actor is a support user who isn't a member,
    on a project that allows support access; its MFA and deletion cross checks
    use that support user.
19. **WORKFLOW-35 req:1.** The spec says triggers are disabled at once, and also
    that the workflow no longer answers. The deleted workflow's webhook may
    answer 403 `trigger_disabled` or 404 `not_found`; anything else fails.
    History is checked by its earlier work order still being there.
20. **WORKFLOW-36.** A sandbox is a project with `parent_id`. All of this
    story's checks, cross-cutting ones too, run in a sandbox, since main might
    be read-only under the feature map.
21. **Main vs sandbox for every other write story (10 to 31, 35, 37).** These
    run on a main project, as the spec allows editors to write anywhere. If a
    build follows the feature map's v3 rule that main is read-only, those checks
    fail; that disagreement is between the feature map and the spec, not between
    builds.
22. **WORKFLOW-37.** The spec has no copy route. The copy is read with `GET` and
    created with `POST`, so the check judges that a read workflow can be created
    again as a separate copy.
23. **WORKFLOW-11.** A specific adaptor version is checked against the adaptor
    catalogue, which answers 503 `not_ready` when it isn't loaded. This file
    seeds an isolated catalogue with the base commit's adaptor test helpers.
24. **Fixtures.** Each project's workflow is created through the Public
    `POST /api/projects/:project_id/workflows` by the owner, so it has the
    snapshot a webhook needs. MFA, deletion, sandbox and support-access settings
    are written to the project row afterwards.
