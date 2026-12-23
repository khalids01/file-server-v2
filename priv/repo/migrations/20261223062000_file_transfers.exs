defmodule App.Repo.Migrations.FileTransfers do
  use Ecto.Migration

  def change do
    create table(:file_transfers, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :user_id, references(:users, type: :uuid, on_delete: :delete_all), null: false
      add :source_id, :uuid, null: false
      add :source_application_id, :uuid, null: false
      add :target_application_id, :uuid, null: false
      add :target_connection_id, :uuid
      add :mode, :string, null: false
      add :status, :string, null: false, default: "queued"
      add :result_file_id, :uuid
      add :created_at, :utc_datetime_usec, null: false
    end

    create index(:file_transfers, [:user_id, :created_at])
  end
end
