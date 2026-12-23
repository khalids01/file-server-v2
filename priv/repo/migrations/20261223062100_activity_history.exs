defmodule App.Repo.Migrations.ActivityHistory do
  use Ecto.Migration

  def up do
    create table(:file_activity) do
      add :user_id, :uuid, null: false
      add :application_id, :uuid, null: false
      add :resource_id, :uuid, null: false
      add :resource_type, :string, null: false
      add :action, :string, null: false
      add :created_at, :utc_datetime_usec, null: false
    end

    create index(:file_activity, [:user_id, :application_id, :id])

    execute """
    CREATE FUNCTION record_file_activity() RETURNS trigger LANGUAGE plpgsql AS $$
    DECLARE event text;
    BEGIN
      IF TG_OP='DELETE' THEN
        event := 'deleted';
        INSERT INTO file_activity(user_id,application_id,resource_id,resource_type,action,created_at)
          VALUES (OLD.user_id, OLD.application_id, OLD.id, 'file', event, now());
        RETURN OLD;
      ELSIF TG_OP='INSERT' THEN
        IF NEW.status='ready' THEN event := 'uploaded'; END IF;
      ELSIF OLD.status <> NEW.status AND NEW.status='ready' THEN
        event := CASE WHEN OLD.status='trashed' THEN 'restored' ELSE 'uploaded' END;
      ELSIF OLD.status <> NEW.status AND NEW.status='trashed' THEN
        event := 'trashed';
      ELSIF OLD.filename IS DISTINCT FROM NEW.filename THEN
        event := 'renamed';
      ELSIF OLD.tags IS DISTINCT FROM NEW.tags THEN
        event := 'tags_updated';
      END IF;
      IF event IS NOT NULL THEN
        INSERT INTO file_activity(user_id,application_id,resource_id,resource_type,action,created_at)
          VALUES (NEW.user_id, NEW.application_id, NEW.id, 'file', event, now());
      END IF;
      RETURN NEW;
    END $$;
    """

    execute "CREATE TRIGGER file_activity_trigger AFTER INSERT OR UPDATE OR DELETE ON stored_files FOR EACH ROW EXECUTE FUNCTION record_file_activity()"

    execute """
    CREATE FUNCTION record_api_key_activity() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      IF TG_OP='INSERT' OR OLD.revoked_at IS DISTINCT FROM NEW.revoked_at THEN
        INSERT INTO file_activity(user_id,application_id,resource_id,resource_type,action,created_at)
          VALUES (NEW.user_id, NEW.application_id, NEW.id, 'key', CASE WHEN TG_OP='INSERT' THEN 'issued' ELSE 'revoked' END, now());
      END IF;
      RETURN NEW;
    END $$;
    """

    execute "CREATE TRIGGER api_key_activity_trigger AFTER INSERT OR UPDATE ON application_keys FOR EACH ROW EXECUTE FUNCTION record_api_key_activity()"
  end

  def down do
    execute "DROP TRIGGER IF EXISTS file_activity_trigger ON stored_files"
    execute "DROP FUNCTION IF EXISTS record_file_activity()"
    execute "DROP TRIGGER IF EXISTS api_key_activity_trigger ON application_keys"
    execute "DROP FUNCTION IF EXISTS record_api_key_activity()"
    drop table(:file_activity)
  end
end
