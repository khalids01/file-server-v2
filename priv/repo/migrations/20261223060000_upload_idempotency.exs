defmodule App.Repo.Migrations.UploadIdempotency do
  use Ecto.Migration

  def change do
    create table(:file_upload_requests, primary_key: false) do
      add :application_id, references(:applications, type: :uuid, on_delete: :delete_all),
        primary_key: true

      add :key_hash, :string, size: 64, primary_key: true
      add :request_hash, :string, size: 64, null: false
      add :file_id, :uuid, null: false
      add :created_at, :utc_datetime_usec, null: false
    end

    create index(:file_upload_requests, [:created_at])
  end
end
