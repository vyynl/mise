defmodule Mise.Repo.Migrations.AddCookbookCoverImage do
  use Ecto.Migration

  def change do
    alter table(:cookbooks) do
      add :image_url, :string
    end
  end
end
