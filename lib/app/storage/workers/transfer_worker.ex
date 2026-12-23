defmodule App.Storage.Workers.TransferWorker do
  use Oban.Worker, queue: :storage_transfer, max_attempts: 5

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"id" => id}}), do: App.Storage.Transfer.perform(id)
end
