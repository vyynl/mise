defmodule Mise.Recipes.IngredientParser do
  @moduledoc """
  Deterministic parser for imported ingredient lines.

  The parser separates the four things a cook edits independently:

      quantity | measure | ingredient | notes

  and keeps the raw line verbatim. Amounts carry a dimension:

    * `:mass`: grams when the source is grams, kg, lb, oz, or an explicit
      `(225g)` equivalent;
    * `:count`: the ingredient's count unit (`clove`, `breast`, `each`, …);
    * `:volume`: cups/tbsp/tsp/ml, converted to grams only later through an
      ingredient density or a per-ingredient conversion row.

  Parentheticals, comma qualifiers, size words and prep descriptors go to
  `notes`; they never become part of the ingredient name. A group heading line
  (`Pork:`) is returned with `group?: true` and no name so the caller can carry
  the group forward without inserting a phantom ingredient.
  """

  alias Mise.Ingredients.InternalApi, as: IngredientsApi
  alias Mise.Measurement

  @descriptors ~w(chopped minced grated sliced diced crushed beaten peeled trimmed
                  roughly finely thinly thick optional fresh dried ground large small
                  medium whole)
  @leading_noise ~w(about approximately around or and plus)
  @note_starters ~w(to taste optional for serving for frying for garnish for dusting
                   preferably or and plus)

  @doc """
  Parses a raw line into a structured map. Never raises.
  """
  def parse(raw) when is_binary(raw) do
    raw = raw |> String.replace(~r/[\r\n]+/u, " ") |> String.trim()
    text = normalize_line(raw)

    if group_heading?(text) do
      empty_result(raw, group: true, group_name: String.trim_trailing(text, ":"))
    else
      do_parse(raw, text)
    end
  end

  def parse(raw), do: empty_result(to_string(raw), [])

  defp empty_result(raw, opts) do
    %{
      raw: String.trim(to_string(raw)),
      name: "",
      notes: nil,
      group_name: Keyword.get(opts, :group_name),
      group?: Keyword.get(opts, :group, false),
      quantity: nil,
      unit: nil,
      amount_dimension: nil,
      measurement_components: [],
      measurement_kind: :unknown,
      grams: nil,
      conversion_source: :none,
      warnings: []
    }
  end

  defp do_parse(raw, text) do
    {core, parens} = extract_parentheticals(text)
    {main, comma_notes} = split_commas(core)
    {measurements, note_parens, explicit_grams} = classify_parens(parens)
    parsed = parse_measurement_expression(main)
    {name, descriptor_notes} = clean_name(parsed.rest)
    descriptor_note = Enum.join(descriptor_notes, " ")
    notes = build_notes([descriptor_note | comma_notes ++ note_parens])

    %{
      raw: String.trim(raw),
      name: name,
      notes: notes,
      group_name: nil,
      group?: false,
      quantity: nil,
      unit: nil,
      amount_dimension: nil,
      measurement_components: [],
      measurement_kind: :unknown,
      grams: nil,
      conversion_source: :none,
      warnings: []
    }
    |> put_measurement(parsed, measurements, explicit_grams)
    |> put_dimension(name)
  end

  # ---------------------------------------------------------------------------
  # Text hygiene
  # ---------------------------------------------------------------------------

  defp normalize_line(raw) do
    raw
    |> String.trim()
    |> String.replace(~r/^[-*•·]\s*/u, "")
    |> String.replace(~r/\s+/u, " ")
    |> String.trim()
  end

  defp group_heading?(text) do
    String.ends_with?(text, ":") and not Regex.match?(~r/\d/, text)
  end

  defp extract_parentheticals(text), do: extract_parentheticals(text, [])

  defp extract_parentheticals(text, acc) do
    case Regex.run(~r/\(([^()]*)\)/u, text) do
      [full, content] ->
        cleaned =
          content
          |> String.trim()
          |> String.trim_leading(",")
          |> String.trim()

        rest = String.replace(text, full, " ", global: false)
        extract_parentheticals(rest, [cleaned | acc])

      nil ->
        {text |> String.replace(~r/\s+/u, " ") |> String.trim(),
         acc |> Enum.reject(&(&1 == "")) |> Enum.reverse()}
    end
  end

  defp split_commas(text) do
    segments =
      text
      |> String.split(~r/,(?!\d)/u)
      |> Enum.map(&String.trim/1)

    main = List.first(segments) || ""
    rest = Enum.drop(segments, 1)

    if parse_measurement_expression(main).quantity do
      {main, rest}
    else
      keep_or_split_qualifiers(main, rest)
    end
  end

  # "Kosher salt, to taste" keeps the qualifier as a note. A comma inside a
  # dish name ("Red Cabbage, Carrot and Mint Salad") is not a note.
  defp keep_or_split_qualifiers(main, rest) do
    case rest do
      [first | _] ->
        if qualifier_phrase?(first) do
          {main, [Enum.join(rest, ", ")]}
        else
          {Enum.join([main | rest], ", "), []}
        end

      [] ->
        {main, []}
    end
  end

  defp qualifier_phrase?(text) do
    first = text |> String.downcase() |> String.split(" ", parts: 2) |> List.first()
    first in @note_starters
  end

  defp classify_parens(parens) do
    Enum.reduce(parens, {[], [], nil}, fn content, {measurements, notes, grams} ->
      case parse_paren_measurement(content) do
        {:ok, components, explicit} ->
          {measurements ++ components, notes, grams || explicit}

        :note ->
          {measurements, notes ++ [content], grams}
      end
    end)
  end

  defp parse_paren_measurement(content) do
    cleaned =
      content
      |> String.trim()
      |> String.replace(~r/^(?:~|about|approximately|approx\.?)\s*/iu, "")

    parsed = parse_measurement_expression(cleaned)

    cond do
      is_nil(parsed.quantity) ->
        :note

      parsed.dimension == :mass and parsed.grams ->
        {:ok, parsed.components, parsed.grams}

      parsed.dimension in [:mass, :volume] ->
        {:ok, parsed.components, nil}

      true ->
        :note
    end
  end

  defp build_notes(notes) do
    notes
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
    |> Enum.join(", ")
    |> case do
      "" -> nil
      text -> text
    end
  end

  # ---------------------------------------------------------------------------
  # Measurement expression
  # ---------------------------------------------------------------------------

  defp parse_measurement_expression(text) do
    {components, rest, kind} = collect_components(String.trim(text), [], :unknown)

    primary = List.first(components)
    parsed = %{components: components, rest: rest, kind: kind}

    case primary do
      nil ->
        Map.merge(parsed, %{quantity: nil, unit: nil, dimension: nil, grams: nil})

      component ->
        grams =
          components
          |> Enum.filter(&(&1.dimension == :mass))
          |> List.last()
          |> case do
            nil -> nil
            mass -> Measurement.mass_in_grams(mass.value, mass.unit)
          end

        Map.merge(parsed, %{
          quantity: component.value,
          unit: component.unit,
          dimension: component.dimension,
          grams: grams
        })
    end
  end

  # Collects "1 lb / 500 g", "4 cups + 2½ Tbsp", or a single measurement.
  defp collect_components("", acc, kind), do: {acc, "", kind}

  defp collect_components(text, acc, kind) do
    case parse_one(text) do
      nil -> {acc, text, kind}
      parsed -> collect_parsed(parsed, acc, kind)
    end
  end

  defp collect_parsed(%{rest: rest} = parsed, acc, kind) do
    cond do
      String.starts_with?(rest, "/") and acc == [] -> collect_equivalent(parsed, kind)
      String.starts_with?(rest, "+") -> collect_additive(parsed, acc)
      true -> collect_single(parsed, acc, kind)
    end
  end

  defp collect_equivalent(%{rest: rest} = parsed, kind) do
    alt_text = rest |> String.trim_leading("/") |> String.trim()

    case parse_one(alt_text) do
      %{rest: alt_rest} = alt ->
        first = %{parsed | role: :equivalent}
        second = %{alt | role: :equivalent}
        collect_components(alt_rest, [first, second], :equivalent)

      _ ->
        {[%{parsed | role: :primary}], rest, kind}
    end
  end

  defp collect_additive(%{rest: rest} = parsed, acc) do
    next = rest |> String.trim_leading("+") |> String.trim()
    collect_components(next, acc ++ [%{parsed | role: :additive}], :additive)
  end

  defp collect_single(%{meta: range_meta, rest: rest} = parsed, acc, kind) do
    role = if acc == [], do: :primary, else: :additive
    kind = if range_meta[:range], do: :range, else: kind
    {acc ++ [%{parsed | role: role}], rest, kind}
  end

  defp parse_one(text) do
    {quantity, rest, meta} = Measurement.take_quantity(text)

    if is_nil(quantity) do
      nil
    else
      {unit, rest} = take_unit(rest, quantity)

      %{
        value: quantity,
        unit: unit,
        dimension: if(unit, do: Measurement.dimension(unit), else: :count),
        meta: meta,
        rest: rest,
        role: :primary
      }
    end
  end

  defp take_unit(text, quantity) do
    text = String.trim_leading(text)

    case Regex.run(~r/^([a-zA-Z]+)\.?\s*(.*)$/u, text) do
      [_, token, rest] -> resolve_unit(token, rest, text, quantity)
      _ -> {infer_count_unit(text, quantity), text}
    end
  end

  defp resolve_unit(token, rest, text, quantity) do
    case Measurement.unit(token) do
      {:ok, unit, _dimension} ->
        rest = String.trim(rest)
        if rest == "", do: {unit, token}, else: {unit, rest}

      :error ->
        {infer_count_unit(rest, quantity), text}
    end
  end

  # "1 chicken breast" has no explicit measure; the tail noun is the count unit.
  # The name deliberately keeps the full identity ("chicken breast").
  defp infer_count_unit(rest, %Decimal{}) do
    candidate =
      rest
      |> String.split(" ", trim: true)
      |> List.last()
      |> singularize()

    case Measurement.unit(candidate) do
      {:ok, unit, :count} -> unit
      _ -> "each"
    end
  end

  defp infer_count_unit(_rest, _quantity), do: nil

  defp singularize(nil), do: nil

  defp singularize(word) do
    word =
      word
      |> String.downcase()
      |> String.trim(".,;:")

    cond do
      String.ends_with?(word, "ies") ->
        String.replace_suffix(word, "ies", "y")

      String.ends_with?(word, "oes") ->
        String.replace_suffix(word, "oes", "o")

      String.ends_with?(word, "ses") ->
        String.replace_suffix(word, "ses", "s")

      String.ends_with?(word, "s") and not String.ends_with?(word, "ss") ->
        String.trim_trailing(word, "s")

      true ->
        word
    end
  end

  # ---------------------------------------------------------------------------
  # Canonical amount
  # ---------------------------------------------------------------------------

  defp put_measurement(result, parsed, paren_components, explicit_grams) do
    components =
      serialize_components(parsed.components || [], paren_components, parsed.kind)

    kind = measurement_kind(parsed.kind, paren_components)
    {quantity, unit, dimension, source} = canonical_amount(parsed, explicit_grams)

    %{
      result
      | quantity: quantity,
        unit: unit,
        amount_dimension: dimension,
        grams: explicit_grams || parsed.grams,
        conversion_source: source,
        measurement_components: components,
        measurement_kind: kind,
        warnings: time_warnings(parsed)
    }
  end

  defp measurement_kind(kind, paren_components) do
    case kind do
      :additive -> :additive
      :equivalent -> :equivalent
      :range -> :range
      _ -> if paren_components != [], do: :equivalent, else: :unknown
    end
  end

  defp canonical_amount(parsed, explicit_grams) do
    cond do
      explicit_grams ->
        {explicit_grams, "g", :mass, :explicit_grams}

      parsed.dimension == :mass and parsed.grams ->
        {parsed.grams, "g", :mass, :unit_table}

      parsed.dimension == :count ->
        {parsed.quantity, parsed.unit || "each", :count, :none}

      parsed.dimension == :volume ->
        {parsed.quantity, parsed.unit, :volume, :none}

      true ->
        {nil, nil, nil, :none}
    end
  end

  defp serialize_components(components, paren_components, kind) do
    main = Enum.map(components, &serialize_component/1)

    paren_role = if kind == :additive, do: "total", else: "equivalent"

    extra =
      paren_components
      |> Enum.map(&serialize_component(&1))
      |> Enum.map(&Map.put(&1, "role", paren_role))

    main ++ extra
  end

  defp serialize_component(component) do
    %{
      "value" => Measurement.format(component.value),
      "unit" => component.unit,
      "role" => Atom.to_string(component.role)
    }
    |> maybe_put_range(component.meta)
  end

  defp maybe_put_range(map, %{range: true, min: min, max: max}) do
    Map.merge(map, %{
      "min" => Measurement.format(min),
      "max" => Measurement.format(max)
    })
  end

  defp maybe_put_range(map, _meta), do: map

  defp time_warnings(_parsed), do: []

  # ---------------------------------------------------------------------------
  # Name / notes
  # ---------------------------------------------------------------------------

  defp clean_name(rest) do
    words =
      rest
      |> String.trim()
      |> String.replace(~r/^of\s+/iu, "")
      |> String.trim()
      |> String.split(" ", trim: true)

    {descriptors, identity} = take_descriptors(words, [])

    name =
      identity
      |> Enum.join(" ")
      |> String.trim()
      |> String.replace(~r/\s+/u, " ")
      |> String.trim_trailing(",")
      |> String.trim()

    name = if name == "", do: Enum.join(descriptors, " "), else: name
    {name, descriptors}
  end

  defp take_descriptors([word | rest] = words, acc) do
    lowered = word |> String.downcase() |> String.trim(".,;:")

    cond do
      lowered in @descriptors ->
        take_descriptors(rest, acc ++ [lowered])

      lowered in @leading_noise ->
        take_descriptors(rest, acc)

      true ->
        {acc, words}
    end
  end

  defp take_descriptors([], acc), do: {acc, []}

  defp put_dimension(result, name) do
    if result.amount_dimension == :count and result.unit == "each" and
         IngredientsApi.count_unit?(singularize(last_word(name))) do
      %{result | unit: singularize(last_word(name))}
    else
      result
    end
  end

  defp last_word(nil), do: nil

  defp last_word(name) do
    name |> String.split(" ", trim: true) |> List.last()
  end
end
