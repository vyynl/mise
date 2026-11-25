defmodule Mise.Planning do
  @moduledoc """
  Planning profiles and preference capture.

  This context owns `planning_profiles`, `planning_variety_tunables`,
  `planning_preference_statements` and `planning_fallback_meals`. It is the only
  writer of those tables; the planner reads them through
  `Mise.Planning.InternalApi`.

  ## What a profile is for

  A profile is optional and 1:1 with a user. It answers the questions the
  planner filters on: how skilled is the cook, which meals does this person eat,
  how long may cooking take, and how much repetition is acceptable. A user
  without a profile takes no part in plan generation.

  ## No silent writes

  Profile settings are saved by an explicit form submit. The preference
  statement is different: a draft is composed in the UI and only the owning
  user's explicit approval writes a row. Approval supersedes the previous
  statement in one transaction, so "frozen but editable" is represented as
  history rather than an overwritten text column.

  ## Nutrition boundary

  Goals are opt-in. Once a profile opts in, `macro_targets/1` keeps producing
  targets for the planner even if the user hides nutrition: the display flag
  controls what is **shown**, not how the plan is computed. Nothing in this
  context renders targets, and the capture statement never contains goal
  language.
  """

  import Ecto.Query

  alias Mise.Accounts

  alias Mise.Planning.{
    FallbackMeal,
    PreferenceCapture,
    PreferenceStatement,
    Profile,
    Targets,
    TimeBudgets,
    VarietyTunables
  }

  alias Mise.Nutrition
  alias Mise.Repo
  alias Mise.Week

  # ---------------------------------------------------------------------------
  # Profiles
  # ---------------------------------------------------------------------------

  @doc "Every profile, ordered by user id. Users are resolved by the caller."
  def list_profiles do
    Repo.all(from p in Profile, order_by: [asc: p.user_id])
  end

  def get_profile(id) when is_integer(id), do: Repo.get(Profile, id)
  def get_profile(_), do: nil

  def get_profile_by_user(%Accounts.User{id: id}), do: get_profile_by_user(id)

  def get_profile_by_user(id) when is_integer(id), do: Repo.get_by(Profile, user_id: id)

  def get_profile_by_user(_), do: nil

  @doc "Creates a profile with default availability, budgets and tunables."
  def create_profile(%Accounts.User{} = user, attrs \\ %{}) do
    attrs = Map.merge(Profile.defaults(), Profile.normalize_attrs(attrs))

    Repo.transaction(fn ->
      with {:ok, profile} <-
             %Profile{user_id: user.id}
             |> Profile.changeset(attrs)
             |> Repo.insert(),
           :ok <- insert_default_tunables(profile) do
        profile
      else
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
  end

  @doc "Returns the user's profile, creating a default one on first use."
  def ensure_profile(%Accounts.User{} = user) do
    case get_profile_by_user(user) do
      nil -> create_profile(user)
      profile -> {:ok, profile}
    end
  end

  def update_profile(%Profile{} = profile, attrs) do
    profile |> Profile.changeset(attrs) |> Repo.update()
  end

  @doc """
  Saves profile fields and the three variety-tunable groups atomically.

  `tunables` is a map keyed by meal type; each value is a map of tunable
  attributes. A failed group rolls the whole save back.
  """
  def update_settings(%Profile{} = profile, attrs, tunables) when is_map(tunables) do
    Repo.transaction(fn ->
      with {:ok, updated} <-
             profile
             |> Profile.changeset(attrs)
             |> Repo.update(),
           :ok <- put_tunables(updated, tunables) do
        updated
      else
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
  end

  # ---------------------------------------------------------------------------
  # Planner inputs
  # ---------------------------------------------------------------------------

  @doc "Variety tunables per meal type, with defaults for absent rows."
  def variety_tunables(%Profile{id: id}) do
    rows = Repo.all(from t in VarietyTunables, where: t.profile_id == ^id)

    Map.new(VarietyTunables.meal_types(), fn meal_type ->
      row = Enum.find(rows, &(&1.meal_type == meal_type))
      {meal_type, VarietyTunables.to_map(row, meal_type)}
    end)
  end

  def upsert_variety_tunables(%Profile{} = profile, meal_type, attrs) do
    attrs = Map.new(attrs) |> Map.put(:meal_type, meal_type)

    case Repo.get_by(VarietyTunables, profile_id: profile.id, meal_type: meal_type) do
      nil ->
        %VarietyTunables{profile_id: profile.id}
        |> VarietyTunables.changeset(attrs)
        |> Repo.insert()

      existing ->
        existing |> VarietyTunables.changeset(attrs) |> Repo.update()
    end
  end

  @doc "Whether the user eats the given meal on the date's weekday, by default."
  def available?(%Profile{} = profile, %Date{} = date, slot_type) do
    day = Week.weekday_key(date)
    to_string(slot_type) in Map.get(profile.availability || %{}, day, [])
  end

  @doc "The user's default cooking budget on the date's weekday, in minutes."
  def time_budget_for(%Profile{} = profile, %Date{} = date) do
    TimeBudgets.minutes_for(profile.time_budget_minutes || %{}, Week.weekday_key(date))
  end

  def skill_level(%Profile{} = profile), do: profile.skill_level

  @doc """
  Macro targets for the planner.

  Returns `{:ok, %{kcal, protein_g, carbs_g, fat_g}}`, `:disabled` when goals
  are off, or `:incomplete` when neither metrics nor explicit targets are
  available.

  Targets are used **silently**: turning `show_nutrition` off hides nutrition
  from the UI but does not stop planning against the user's opt-in goals (spec
  §4, "the planner still uses targets silently for users who opted in"). The
  display flag is enforced where content is rendered, not here.

  Callers must treat every non-`{:ok, _}` result as "no macro targeting", never
  as zero.
  """
  def macro_targets(%Profile{} = profile) do
    if profile.goals_opt_in do
      Targets.resolve(profile)
    else
      :disabled
    end
  end

  # ---------------------------------------------------------------------------
  # Assumed / fallback meals
  # ---------------------------------------------------------------------------

  @doc """
  Fallback rows for a profile, keyed by meal type, with an empty row of
  defaults for every type that has not been configured.
  """
  def fallback_meals(%Profile{id: profile_id}) do
    rows =
      Repo.all(
        from f in FallbackMeal,
          where: f.profile_id == ^profile_id,
          order_by: [asc: f.meal_type]
      )

    Map.new(FallbackMeal.meal_types(), fn meal_type ->
      row = Enum.find(rows, &(&1.meal_type == meal_type))

      {meal_type,
       row || %FallbackMeal{profile_id: profile_id, meal_type: meal_type, enabled: false}}
    end)
  end

  def get_fallback_meal(%Profile{id: profile_id}, meal_type)
      when meal_type in [:breakfast, :lunch, :dinner, :snacks] do
    Repo.get_by(FallbackMeal, profile_id: profile_id, meal_type: meal_type)
  end

  @doc """
  Creates or updates the fallback for one meal type.

  There is no day dimension and at most one row per type. Blank numeric fields
  are stored as `nil`, so an incomplete row is ignored by the planner rather
  than read as zero.
  """
  def upsert_fallback_meal(%Profile{} = profile, meal_type, attrs)
      when meal_type in [:breakfast, :lunch, :dinner, :snacks] do
    attrs =
      attrs
      |> normalize_fallback_attrs()
      |> Map.put(:meal_type, meal_type)

    case get_fallback_meal(profile, meal_type) do
      nil ->
        %FallbackMeal{profile_id: profile.id}
        |> FallbackMeal.changeset(attrs)
        |> Repo.insert()

      existing ->
        existing |> FallbackMeal.changeset(attrs) |> Repo.update()
    end
  end

  @doc """
  Saves several fallback rows in one transaction.

  `rows` is `[{meal_type, attrs}]`. A validation error rolls every row back, so
  the planning form can never leave half of the assumed meals written.
  """
  def save_fallback_meals(%Profile{} = profile, rows) when is_list(rows) do
    Repo.transaction(fn -> put_fallback_rows(profile, rows) end)
  end

  defp put_fallback_rows(profile, rows) do
    Enum.reduce_while(rows, [], fn {meal_type, attrs}, acc ->
      case upsert_fallback_meal(profile, meal_type, attrs) do
        {:ok, row} -> {:cont, [row | acc]}
        {:error, changeset} -> {:halt, Repo.rollback(changeset)}
      end
    end)
  end

  def delete_fallback_meal(%Profile{} = profile, meal_type)
      when meal_type in [:breakfast, :lunch, :dinner, :snacks] do
    case get_fallback_meal(profile, meal_type) do
      nil ->
        {:ok, 0}

      row ->
        Repo.delete!(row)
        {:ok, 1}
    end
  end

  @doc "Fallback rows that should contribute to planning: enabled and complete."
  def complete_fallback_meals(%Profile{} = profile) do
    profile
    |> fallback_meals()
    |> Enum.filter(fn {_meal_type, row} -> FallbackMeal.complete?(row) end)
    |> Map.new()
  end

  defp normalize_fallback_attrs(attrs) when is_map(attrs) do
    allowed = %{
      "name" => :name,
      "kcal" => :kcal,
      "protein_g" => :protein_g,
      "carbs_g" => :carbs_g,
      "fat_g" => :fat_g,
      "enabled" => :enabled
    }

    Enum.reduce(attrs, %{}, fn {key, value}, acc ->
      case key do
        key when is_atom(key) -> Map.put(acc, key, normalize_fallback_value(value))
        key when is_binary(key) -> maybe_put_fallback(acc, allowed, key, value)
        _other -> acc
      end
    end)
  end

  defp normalize_fallback_attrs(_attrs), do: %{}

  defp maybe_put_fallback(acc, allowed, key, value) do
    case Map.fetch(allowed, key) do
      {:ok, field} -> Map.put(acc, field, normalize_fallback_value(value))
      :error -> acc
    end
  end

  defp normalize_fallback_value(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      "true" -> true
      "false" -> false
      trimmed -> trimmed
    end
  end

  defp normalize_fallback_value(value), do: value

  # ---------------------------------------------------------------------------
  # Display-flag events
  # ---------------------------------------------------------------------------

  @pubsub Mise.PubSub

  @doc """
  Subscribes the caller to this user's planning display-flag changes.

  The planning screen re-reads `show_nutrition` on mount and on every event, but
  an idle socket would otherwise keep rendering a stale goals block after the
  flag is changed from the security or admin screens.
  """
  def subscribe(user_id) when is_integer(user_id) do
    Phoenix.PubSub.subscribe(@pubsub, topic(user_id))
  end

  @doc "Notifies a user's open planning screen that `show_nutrition` changed."
  def broadcast_nutrition_change(user_id) when is_integer(user_id) do
    Phoenix.PubSub.broadcast(@pubsub, topic(user_id), :nutrition_changed)
  end

  defp topic(user_id), do: "planning:user:#{user_id}"

  # ---------------------------------------------------------------------------
  # Preference statements
  # ---------------------------------------------------------------------------

  def current_statement(%Profile{id: profile_id}) do
    Repo.one(
      from s in PreferenceStatement,
        where: s.profile_id == ^profile_id and is_nil(s.superseded_at)
    )
  end

  @doc "Number of statements ever approved for the profile."
  def statement_count(%Profile{id: profile_id}) do
    Repo.aggregate(
      from(s in PreferenceStatement, where: s.profile_id == ^profile_id),
      :count,
      :id
    )
  end

  def list_statements(%Profile{id: profile_id}) do
    Repo.all(
      from s in PreferenceStatement,
        where: s.profile_id == ^profile_id,
        order_by: [desc: s.approved_at, desc: s.id]
    )
  end

  @doc """
  Composes a statement draft from the current settings (no writes).

  The draft describes food preferences only. Goals and targets stay in their
  structured fields: the statement is a long-lived frozen text, and a nutrition
  clause in it would outlive an opt-out.
  """
  def draft_statement(%Profile{} = profile) do
    PreferenceCapture.compose(profile, variety_tunables(profile))
  end

  @doc """
  Statement text that is safe to render for the profile's current nutrition
  setting.

  Statements are frozen text, so an old body may contain goal language from
  before the user turned nutrition display off. The known legacy clause is
  stripped first, then the text passes through `Mise.Nutrition.filter/2` as the
  general safety layer. If the filter blocks what remains, the statement renders
  as an empty string rather than leaking it.

  Pass `show_nutrition?` to filter for the caller's flag instead of re-reading
  the database; prompt builders use this so the prompt constraint and the
  statement text cannot disagree.
  """
  def renderable_statement(profile, statement, show_nutrition? \\ nil)

  def renderable_statement(
        %Profile{} = profile,
        %PreferenceStatement{} = statement,
        show_nutrition?
      ) do
    if show_nutrition?(profile, show_nutrition?) do
      statement.body
    else
      statement.body
      |> PreferenceCapture.strip_goal_language()
      |> then(&Nutrition.filter(&1, show_nutrition: false))
      |> case do
        {:ok, filtered} -> filtered
        {:blocked, _reason} -> ""
      end
    end
  end

  @doc "The current statement as safe-to-render text, or nil."
  def current_statement_text(%Profile{} = profile, show_nutrition? \\ nil) do
    case current_statement(profile) do
      nil -> nil
      statement -> renderable_statement(profile, statement, show_nutrition?)
    end
  end

  @doc """
  Whether the owning user still displays nutrition.

  This is the read-time gate for stored nutrition content; `goals_visible?/1`
  additionally requires an active goal and is used for composing.
  """
  def nutrition_visible?(%Profile{} = profile) do
    match?(%{show_nutrition: true}, Accounts.get_user(profile.user_id))
  end

  defp show_nutrition?(%Profile{} = profile, nil), do: nutrition_visible?(profile)
  defp show_nutrition?(_profile, true), do: true
  defp show_nutrition?(_profile, _show_nutrition?), do: false

  @doc """
  True when goal content may be *shown*: goals are on, nutrition is displayed,
  and targets are computable. Planning does not depend on this.
  """
  def goals_visible?(%Profile{} = profile) do
    profile.goals_opt_in and nutrition_visible?(profile) and
      match?({:ok, _}, macro_targets(profile))
  end

  @doc """
  Freezes a statement. Only the profile's owner may approve it.

  The previous current statement (if any) is superseded in the same
  transaction that inserts the new one.
  """
  def approve_preference_statement(profile, actor, body, opts \\ [])

  def approve_preference_statement(%Profile{} = profile, %Accounts.User{} = actor, body, opts) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    with :ok <- authorize_owner(profile, actor),
         {:ok, body} <- normalize_body(body) do
      Repo.transaction(fn -> freeze_statement(profile, body, opts, now) end)
    end
  end

  def approve_preference_statement(_profile, _actor, _body, _opts),
    do: {:error, :forbidden}

  # ---------------------------------------------------------------------------
  # Internals
  # ---------------------------------------------------------------------------

  defp insert_default_tunables(%Profile{} = profile) do
    Enum.reduce_while(VarietyTunables.meal_types(), :ok, fn meal_type, :ok ->
      case upsert_variety_tunables(profile, meal_type, Profile.tunable_defaults(meal_type)) do
        {:ok, _tunables} -> {:cont, :ok}
        {:error, changeset} -> {:halt, {:error, changeset}}
      end
    end)
  end

  defp put_tunables(%Profile{} = profile, tunables) do
    allowed = VarietyTunables.meal_types()

    with {:ok, normalized} <- normalize_tunables(tunables, allowed) do
      upsert_tunables(profile, normalized)
    end
  end

  defp upsert_tunables(profile, normalized) do
    Enum.reduce_while(normalized, :ok, fn {meal_type, attrs}, :ok ->
      case upsert_variety_tunables(profile, meal_type, attrs) do
        {:ok, _tunables} -> {:cont, :ok}
        {:error, changeset} -> {:halt, {:error, changeset}}
      end
    end)
  end

  defp normalize_tunables(tunables, allowed) do
    Enum.reduce_while(tunables, {:ok, %{}}, fn {meal_type, attrs}, {:ok, acc} ->
      case meal_type(meal_type, allowed) do
        nil -> {:halt, {:error, :unknown_meal_type}}
        key -> {:cont, {:ok, Map.put(acc, key, attrs)}}
      end
    end)
  end

  defp meal_type(meal_type, allowed) when is_atom(meal_type) do
    if meal_type in allowed, do: meal_type
  end

  defp meal_type(meal_type, allowed) when is_binary(meal_type) do
    Enum.find(allowed, &(Atom.to_string(&1) == meal_type))
  end

  defp meal_type(_meal_type, _allowed), do: nil

  defp freeze_statement(profile, body, opts, now) do
    Repo.update_all(
      from(s in PreferenceStatement,
        where: s.profile_id == ^profile.id and is_nil(s.superseded_at)
      ),
      set: [superseded_at: now]
    )

    %PreferenceStatement{profile_id: profile.id}
    |> PreferenceStatement.changeset(%{
      body: body,
      source: Keyword.get(opts, :source, :manual),
      approved_at: now
    })
    |> Repo.insert()
    |> case do
      {:ok, statement} -> statement
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  defp authorize_owner(%Profile{user_id: user_id}, %Accounts.User{id: user_id}), do: :ok
  defp authorize_owner(_profile, _actor), do: {:error, :forbidden}

  defp normalize_body(body) when is_binary(body) do
    case String.trim(body) do
      "" -> {:error, :empty_statement}
      text -> {:ok, text}
    end
  end

  defp normalize_body(_), do: {:error, :empty_statement}
end
