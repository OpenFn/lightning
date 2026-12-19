defmodule Lightning.Repo.Migrations.AddClaimLeaseToRuns do
  use Ecto.Migration

  # `claim_expires_at` is the deadline for a worker to join the run's channel
  # after claiming it. The claim sets it and the join clears it, so a claimed
  # run still holding one past the deadline never reached its worker and can go
  # back on the queue. Existing rows are left NULL: a claim made before this
  # column existed can't say whether its worker joined, so it keeps the old
  # path of being marked lost rather than risk running twice.
  #
  # `requeue_count` caps how many times one run can be put back, so a run
  # whose claim reply fails every time still ends up lost instead of cycling.
  def change do
    alter table(:runs) do
      add :claim_expires_at, :utc_datetime_usec
      add :requeue_count, :integer, null: false, default: 0
    end
  end
end
