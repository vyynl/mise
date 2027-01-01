defmodule Mise.Router.TaxonomyTest do
  use ExUnit.Case, async: true

  alias Mise.Router.Taxonomy

  test "lists the intent vocabulary and predicates" do
    assert Taxonomy.ids() == Mise.Intents.ids()
    assert Taxonomy.chat_ids() == Taxonomy.ids()
    assert Taxonomy.prose_ids() == ["qa.general"]

    assert Taxonomy.prose?("qa.general")
    refute Taxonomy.prose?("shopping.add")

    assert Taxonomy.admin_id?("admin.users")
    refute Taxonomy.admin_id?("shopping.add")

    assert Taxonomy.action?("shopping.add")
    refute Taxonomy.action?("qa.general")
    refute Taxonomy.action?("admin.users")

    assert Taxonomy.known?("shopping.add")
    assert Taxonomy.known?("admin.users")
    refute Taxonomy.known?("not.an.intent")
  end
end
