defmodule Mise.Repo.Migrations.AddCookbookAuthor do
  use Ecto.Migration

  def change do
    alter table(:cookbooks) do
      add :author, :string
    end
  end
end
