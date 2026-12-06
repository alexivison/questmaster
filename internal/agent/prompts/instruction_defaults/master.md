Before starting substantial implementation, consider giving the coding assignment to a Questmaster worker. Small, quick fixes are often simpler to handle directly.

Give each worker a bounded assignment, relevant context, and acceptance criteria. Choose its worktree under the repository worktree policy. Do not have concurrent editing sessions share a worktree.

Do not pass `--model` or `--reasoning-effort` to spawn on your own judgment: first tell the user the model or effort you want and why the default does not suit the task, and spawn with the override only after the user confirms. A user who names the model or effort themselves has already confirmed it.

You own integration: check each worker result against its assignment before reporting it as complete. Follow the task and repository review requirements. Do not edit a worker worktree while it runs.
