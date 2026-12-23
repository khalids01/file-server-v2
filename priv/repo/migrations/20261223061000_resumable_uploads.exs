defmodule App.Repo.Migrations.ResumableUploads do
  use Ecto.Migration

  def change do
    create table(:resumable_uploads, primary_key: false) do
      add :id, :uuid, primary_key: true

      add :application_id, references(:applications, type: :uuid, on_delete: :delete_all),
        null: false

      add :user_id, references(:users, type: :uuid, on_delete: :delete_all), null: false
      add :filename, :string, null: false
      add :content_type, :string, null: false
      add :size, :bigint, null: false
      add :tags, {:array, :text}, null: false, default: []
      add :file_id, :uuid
      add :expires_at, :utc_datetime_usec, null: false
    end

    create index(:resumable_uploads, [:expires_at])
  end
end
