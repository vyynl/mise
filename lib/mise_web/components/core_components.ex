defmodule MiseWeb.CoreComponents do
  @moduledoc """
  Provides core UI components.

  At first glance, this module may seem daunting, but its goal is to provide
  core building blocks for your application, such as tables, forms, and
  inputs. The components consist mostly of markup and are well-documented
  with doc strings and declarative assigns. You may customize and style
  them in any way you want, based on your application growth and needs.

  The foundation for styling is Tailwind CSS, a utility-first CSS framework,
  augmented with daisyUI, a Tailwind CSS plugin that provides UI components
  and themes. Here are useful references:

    * [daisyUI](https://daisyui.com/docs/intro/) - a good place to get
      started and see the available components.

    * [Tailwind CSS](https://tailwindcss.com) - the foundational framework
      we build on. You will use it for layout, sizing, flexbox, grid, and
      spacing.

    * [Heroicons](https://heroicons.com) - see `icon/1` for usage.

    * [Phoenix.Component](https://phoenix-live-view.hexdocs.pm/Phoenix.Component.html) -
      the component system used by Phoenix. Some components, such as `<.link>`
      and `<.form>`, are defined there.

  """
  use Phoenix.Component
  use Gettext, backend: MiseWeb.Gettext

  alias MiseWeb.Markdown, as: MarkdownRenderer
  alias Phoenix.HTML.Form
  alias Phoenix.LiveView.JS

  @doc """
  Renders flash notices.

  ## Examples

      <.flash kind={:info} flash={@flash} />
      <.flash
        id="welcome-back"
        kind={:info}
        phx-mounted={show("#welcome-back") |> JS.remove_attribute("hidden")}
        hidden
      >
        Welcome Back!
      </.flash>
  """
  attr :id, :string, doc: "the optional id of flash container"
  attr :flash, :map, default: %{}, doc: "the map of flash messages to display"
  attr :title, :string, default: nil
  attr :kind, :atom, values: [:info, :error], doc: "used for styling and flash lookup"
  attr :auto_hide, :boolean, default: true, doc: "automatically hide after a countdown"
  attr :auto_hide_ms, :integer, default: nil, doc: "override the countdown duration"
  attr :rest, :global, doc: "the arbitrary HTML attributes to add to the flash container"

  slot :inner_block, doc: "the optional inner block that renders the flash message"

  def flash(assigns) do
    assigns = assign_new(assigns, :id, fn -> "flash-#{assigns.kind}" end)
    duration = assigns.auto_hide_ms || if(assigns.kind == :error, do: 9_000, else: 6_000)
    assigns = assign(assigns, :duration, duration)

    ~H"""
    <div
      :if={msg = render_slot(@inner_block) || Phoenix.Flash.get(@flash, @kind)}
      id={@id}
      phx-click={JS.push("lv:clear-flash", value: %{key: @kind}) |> hide("##{@id}")}
      role="alert"
      data-flash-kind={to_string(@kind)}
      data-flash-auto-hide={to_string(@auto_hide)}
      data-flash-duration={to_string(@duration)}
      style={"--flash-duration: #{@duration}ms"}
      class={[
        "toast toast-top toast-end top-16 z-50 max-h-[calc(100dvh_-_5rem)] overflow-y-auto overscroll-contain",
        @auto_hide && "flash-auto-hide"
      ]}
      {@rest}
    >
      <div class={[
        "alert relative w-[calc(100vw_-_2rem)] max-w-96 overflow-hidden text-wrap",
        @kind == :info && "alert-info",
        @kind == :error && "alert-error"
      ]}>
        <.icon :if={@kind == :info} name="hero-information-circle" class="size-5 shrink-0" />
        <.icon :if={@kind == :error} name="hero-exclamation-circle" class="size-5 shrink-0" />
        <div>
          <p :if={@title} class="font-semibold">{@title}</p>
          <p>{msg}</p>
        </div>
        <div class="flex-1" />
        <button type="button" class="group self-start cursor-pointer" aria-label={gettext("close")}>
          <.icon name="hero-x-mark" class="size-5 opacity-40 group-hover:opacity-70" />
        </button>
        <div :if={@auto_hide} class="flash-progress" aria-hidden="true"></div>
      </div>
    </div>
    """
  end

  @doc """
  Renders a button with navigation support.

  ## Examples

      <.button>Send!</.button>
      <.button phx-click="go" variant="primary">Send!</.button>
      <.button navigate={~p"/"}>Home</.button>
  """
  attr :rest, :global, include: ~w(href navigate patch method download name value disabled)
  attr :class, :any
  attr :variant, :string, values: ~w(primary outline ghost error soft)

  attr :size, :string, default: nil, values: [nil, "sm", "xs"]

  slot :inner_block, required: true

  def button(%{rest: rest} = assigns) do
    variants = %{
      "primary" => "btn-primary",
      "outline" => "btn-outline",
      "ghost" => "btn-ghost",
      "error" => "btn-error btn-outline",
      "soft" => "btn-primary btn-soft",
      nil => "btn-primary btn-soft"
    }

    assigns =
      assigns
      |> assign_new(:class, fn ->
        [
          "btn",
          Map.fetch!(variants, assigns[:variant]),
          assigns[:size] && "btn-#{assigns[:size]}"
        ]
      end)

    if rest[:href] || rest[:navigate] || rest[:patch] do
      ~H"""
      <.link class={@class} {@rest}>
        {render_slot(@inner_block)}
      </.link>
      """
    else
      ~H"""
      <button class={@class} {@rest}>
        {render_slot(@inner_block)}
      </button>
      """
    end
  end

  @doc """
  Renders an input with label and error messages.

  A `Phoenix.HTML.FormField` may be passed as argument,
  which is used to retrieve the input name, id, and values.
  Otherwise all attributes may be passed explicitly.

  ## Types

  This function accepts all HTML input types, considering that:

    * You may also set `type="select"` to render a `<select>` tag

    * `type="checkbox"` is used exclusively to render boolean values

    * For live file uploads, see `Phoenix.Component.live_file_input/1`

  See https://developer.mozilla.org/en-US/docs/Web/HTML/Element/input
  for more information. Unsupported types, such as radio, are best
  written directly in your templates.

  ## Examples

  ```heex
  <.input field={@form[:email]} type="email" />
  <.input name="my-input" errors={["oh no!"]} />
  ```

  ## Select type

  When using `type="select"`, you must pass the `options` and optionally
  a `value` to mark which option should be preselected.

  ```heex
  <.input field={@form[:user_type]} type="select" options={["Admin": "admin", "User": "user"]} />
  ```

  For more information on what kind of data can be passed to `options` see
  [`options_for_select`](https://phoenix-html.hexdocs.pm/Phoenix.HTML.Form.html#options_for_select/2).
  """
  attr :id, :any, default: nil
  attr :name, :any
  attr :label, :string, default: nil
  attr :value, :any

  attr :type, :string,
    default: "text",
    values: ~w(checkbox color date datetime-local email file month number password
               search select tel text textarea time url week hidden)

  attr :field, Phoenix.HTML.FormField,
    doc: "a form field struct retrieved from the form, for example: @form[:email]"

  attr :errors, :list, default: []
  attr :checked, :boolean, doc: "the checked flag for checkbox inputs"
  attr :prompt, :string, default: nil, doc: "the prompt for select inputs"
  attr :options, :list, doc: "the options to pass to Phoenix.HTML.Form.options_for_select/2"
  attr :multiple, :boolean, default: false, doc: "the multiple flag for select inputs"
  attr :class, :any, default: nil, doc: "the input class to use over defaults"
  attr :error_class, :any, default: nil, doc: "the input error class to use over defaults"

  attr :rest, :global,
    include: ~w(accept autocomplete capture cols disabled form list max maxlength min minlength
                multiple pattern placeholder readonly required rows size step)

  def input(%{field: %Phoenix.HTML.FormField{} = field} = assigns) do
    errors = if Phoenix.Component.used_input?(field), do: field.errors, else: []

    assigns
    |> assign(field: nil, id: assigns.id || field.id)
    |> assign(:errors, Enum.map(errors, &translate_error(&1)))
    |> assign_new(:name, fn -> if assigns.multiple, do: field.name <> "[]", else: field.name end)
    |> assign_new(:value, fn -> field.value end)
    |> input()
  end

  def input(%{type: "hidden"} = assigns) do
    ~H"""
    <input type="hidden" id={@id} name={@name} value={@value} {@rest} />
    """
  end

  def input(%{type: "checkbox"} = assigns) do
    assigns =
      assign_new(assigns, :checked, fn ->
        Form.normalize_value("checkbox", assigns[:value])
      end)

    ~H"""
    <div class="fieldset mb-2">
      <label for={@id}>
        <input
          type="hidden"
          name={@name}
          value="false"
          disabled={@rest[:disabled]}
          form={@rest[:form]}
        />
        <span class="label">
          <input
            type="checkbox"
            id={@id}
            name={@name}
            value="true"
            checked={@checked}
            class={@class || "checkbox checkbox-sm"}
            {@rest}
          />{@label}
        </span>
      </label>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(%{type: "select"} = assigns) do
    ~H"""
    <div class="fieldset mb-2">
      <label for={@id}>
        <span :if={@label} class="label mb-1">{@label}</span>
        <select
          id={@id}
          name={@name}
          class={[@class || "w-full select", @errors != [] && (@error_class || "select-error")]}
          multiple={@multiple}
          aria-invalid={to_string(@errors != [])}
          aria-describedby={@errors != [] && "#{@id}-error"}
          {@rest}
        >
          <option :if={@prompt} value="">{@prompt}</option>
          {Form.options_for_select(@options, @value)}
        </select>
      </label>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(%{type: "textarea"} = assigns) do
    ~H"""
    <div class="fieldset mb-2">
      <label for={@id}>
        <span :if={@label} class="label mb-1">{@label}</span>
        <textarea
          id={@id}
          name={@name}
          class={[
            @class || "w-full textarea",
            @errors != [] && (@error_class || "textarea-error")
          ]}
          aria-invalid={to_string(@errors != [])}
          aria-describedby={@errors != [] && "#{@id}-error"}
          {@rest}
        >{Form.normalize_value("textarea", @value)}</textarea>
      </label>
      <.error :for={msg <- @errors} id={"#{@id}-error"}>{msg}</.error>
    </div>
    """
  end

  # All other inputs text, datetime-local, url, password, etc. are handled here...
  def input(assigns) do
    ~H"""
    <div class="fieldset mb-2">
      <label for={@id}>
        <span :if={@label} class="label mb-1">{@label}</span>
        <input
          type={@type}
          name={@name}
          id={@id}
          value={Form.normalize_value(@type, @value)}
          class={[
            @class || "w-full input",
            @errors != [] && (@error_class || "input-error")
          ]}
          aria-invalid={to_string(@errors != [])}
          aria-describedby={@errors != [] && "#{@id}-error"}
          {@rest}
        />
      </label>
      <.error :for={msg <- @errors} id={"#{@id}-error"}>{msg}</.error>
    </div>
    """
  end

  # Helper used by inputs to generate form errors
  attr :id, :string, default: nil
  slot :inner_block, required: true

  defp error(assigns) do
    ~H"""
    <p id={@id} class="mt-1.5 flex gap-2 items-center text-sm text-error">
      <.icon name="hero-exclamation-circle" class="size-5" />
      {render_slot(@inner_block)}
    </p>
    """
  end

  @doc """
  Renders a header with title.
  """
  slot :inner_block, required: true
  slot :subtitle
  slot :actions

  def header(assigns) do
    ~H"""
    <header class={[@actions != [] && "flex items-center justify-between gap-6", "pb-4"]}>
      <div>
        <h1 class="text-lg font-semibold leading-8">
          {render_slot(@inner_block)}
        </h1>
        <p :if={@subtitle != []} class="text-sm text-base-content/70">
          {render_slot(@subtitle)}
        </p>
      </div>
      <div class="flex-none">{render_slot(@actions)}</div>
    </header>
    """
  end

  @doc """
  Renders a table with generic styling.

  ## Examples

      <.table id="users" rows={@users}>
        <:col :let={user} label="id">{user.id}</:col>
        <:col :let={user} label="username">{user.username}</:col>
      </.table>
  """
  attr :id, :string, required: true
  attr :rows, :list, required: true
  attr :row_id, :any, default: nil, doc: "the function for generating the row id"
  attr :row_click, :any, default: nil, doc: "the function for handling phx-click on each row"

  attr :row_item, :any,
    default: &Function.identity/1,
    doc: "the function for mapping each row before calling the :col and :action slots"

  slot :col, required: true do
    attr :label, :string
  end

  slot :action, doc: "the slot for showing user actions in the last table column"

  def table(assigns) do
    assigns =
      with %{rows: %Phoenix.LiveView.LiveStream{}} <- assigns do
        assign(assigns, row_id: assigns.row_id || fn {id, _item} -> id end)
      end

    ~H"""
    <table class="table table-zebra">
      <thead>
        <tr>
          <th :for={col <- @col}>{col[:label]}</th>
          <th :if={@action != []}>
            <span class="sr-only">{gettext("Actions")}</span>
          </th>
        </tr>
      </thead>
      <tbody id={@id} phx-update={is_struct(@rows, Phoenix.LiveView.LiveStream) && "stream"}>
        <tr :for={row <- @rows} id={@row_id && @row_id.(row)}>
          <td
            :for={col <- @col}
            phx-click={@row_click && @row_click.(row)}
            class={@row_click && "hover:cursor-pointer"}
          >
            {render_slot(col, @row_item.(row))}
          </td>
          <td :if={@action != []} class="w-0 font-semibold">
            <div class="flex gap-4">
              <%= for action <- @action do %>
                {render_slot(action, @row_item.(row))}
              <% end %>
            </div>
          </td>
        </tr>
      </tbody>
    </table>
    """
  end

  @doc """
  Renders a data list.

  ## Examples

      <.list>
        <:item title="Title">{@post.title}</:item>
        <:item title="Views">{@post.views}</:item>
      </.list>
  """
  slot :item, required: true do
    attr :title, :string, required: true
  end

  def list(assigns) do
    ~H"""
    <ul class="list">
      <li :for={item <- @item} class="list-row">
        <div class="list-col-grow">
          <div class="font-bold">{item.title}</div>
          <div>{render_slot(item)}</div>
        </div>
      </li>
    </ul>
    """
  end

  @doc """
  Renders a [Heroicon](https://heroicons.com).

  Heroicons come in three styles: outline, solid, and mini.
  By default, the outline style is used, but solid and mini may
  be applied by using the `-solid` and `-mini` suffix.

  You can customize the size and colors of the icons by setting
  width, height, and background color classes.

  Icons are extracted from the `deps/heroicons` directory and bundled within
  your compiled app.css by the plugin in `assets/vendor/heroicons.js`.

  ## Examples

      <.icon name="hero-x-mark" />
      <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
  """
  attr :name, :string, required: true
  attr :class, :any, default: "size-4"

  def icon(%{name: "hero-" <> _} = assigns) do
    ~H"""
    <span class={[@name, @class]} />
    """
  end

  @doc """
  Page title block. Every signed-in page renders exactly one `h1` through this
  component (or an equivalent single heading).

  ## Examples

      <.page_header>
        Recipes
        <:subtitle>Everything the household cooks.</:subtitle>
        <:actions><.button navigate={~p"/recipes/new"}>New recipe</.button></:actions>
      </.page_header>
  """
  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true
  slot :subtitle
  slot :meta
  slot :actions

  def page_header(assigns) do
    ~H"""
    <header class={["flex flex-wrap items-end justify-between gap-3", @class]} {@rest}>
      <div class="min-w-0 space-y-1">
        <h1 class="display-lg">{render_slot(@inner_block)}</h1>
        <p :if={@subtitle != []} class="max-w-reading text-sm muted">
          {render_slot(@subtitle)}
        </p>
        <div :if={@meta != []} class="flex flex-wrap items-center gap-2 text-xs muted">
          {render_slot(@meta)}
        </div>
      </div>
      <div :if={@actions != []} class="flex flex-wrap items-center gap-2">
        {render_slot(@actions)}
      </div>
    </header>
    """
  end

  @doc """
  Top-level tabs for the Configure area, which combines planning defaults and
  account security under one navigation destination.
  """
  attr :section, :atom, required: true, values: [:planning, :security]

  def configure_tabs(assigns) do
    ~H"""
    <nav class="mt-4 flex flex-wrap items-center gap-1" aria-label="Configure sections">
      <.link
        navigate="/settings/planning"
        class={["btn btn-sm", @section == :planning && "btn-active"]}
        aria-current={@section == :planning && "page"}
      >
        Planning profile
      </.link>
      <.link
        navigate="/settings/security"
        class={["btn btn-sm", @section == :security && "btn-active"]}
        aria-current={@section == :security && "page"}
      >
        Security
      </.link>
    </nav>
    """
  end

  @doc "Renders safe Markdown HTML inside the shared reading styles."
  attr :text, :any, required: true
  attr :class, :any, default: nil

  def markdown_body(assigns) do
    ~H"""
    <div class={["markdown-body", @class]}>{MarkdownRenderer.to_html(@text)}</div>
    """
  end

  @doc "Markdown textarea with format buttons for non-Markdown users."
  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :value, :any, default: ""
  attr :rows, :integer, default: 4
  attr :placeholder, :string, default: nil
  attr :required, :boolean, default: false
  attr :class, :any, default: nil

  attr :tools, :list,
    default: [:bold, :italic, :heading, :bullet_list, :ordered_list, :link, :quote, :table]

  def markdown_textarea(assigns) do
    ~H"""
    <div
      id={"#{@id}-markdown"}
      class="markdown-editor overflow-hidden rounded-field border border-base-300 bg-base-100 focus-within:border-primary/60"
      phx-hook="MarkdownEditor"
      data-markdown-target={@id}
      data-markdown-placeholder={@placeholder || "Write here or use the toolbar."}
    >
      <div
        class="flex flex-wrap items-center gap-1 border-b border-base-200 bg-base-200/50 px-1.5 py-1"
        role="toolbar"
        aria-label="Markdown formatting"
      >
        <button
          :for={tool <- @tools}
          type="button"
          class="min-h-8 min-w-8 rounded-field px-2 py-1 text-xs font-semibold text-base-content/75 transition hover:bg-base-300 hover:text-base-content focus-visible:ring-2 focus-visible:ring-primary/40"
          data-markdown-command={tool}
          data-markdown-target={@id}
          aria-label={markdown_tool_label(tool)}
          title={markdown_tool_label(tool)}
        >
          {markdown_tool_text(tool)}
        </button>
      </div>
      <div
        id={"#{@id}-surface"}
        class="markdown-body md-surface px-3 py-2"
        data-markdown-surface
        phx-update="ignore"
        style={"min-height: #{@rows * 1.65}rem"}
      >
      </div>
      <textarea
        id={@id}
        name={@name}
        rows={@rows}
        placeholder={@placeholder}
        required={@required}
        class={[
          "md-source textarea resize-y rounded-none border-0 bg-transparent focus:outline-none",
          @class
        ]}
      >{@value}</textarea>
    </div>
    """
  end

  defp markdown_tool_label(:bold), do: "Bold"
  defp markdown_tool_label(:italic), do: "Italic"
  defp markdown_tool_label(:heading), do: "Heading"
  defp markdown_tool_label(:bullet_list), do: "Bullet list"
  defp markdown_tool_label(:ordered_list), do: "Numbered list"
  defp markdown_tool_label(:link), do: "Link"
  defp markdown_tool_label(:quote), do: "Quote"
  defp markdown_tool_label(:table), do: "Table"
  defp markdown_tool_label(other), do: to_string(other)

  defp markdown_tool_text(:bold), do: "B"
  defp markdown_tool_text(:italic), do: "I"
  defp markdown_tool_text(:heading), do: "H2"
  defp markdown_tool_text(:bullet_list), do: "• List"
  defp markdown_tool_text(:ordered_list), do: "1. List"
  defp markdown_tool_text(:link), do: "Link"
  defp markdown_tool_text(:quote), do: "Quote"
  defp markdown_tool_text(:table), do: "Table"
  defp markdown_tool_text(other), do: to_string(other)

  @doc "Image URL field with a matching single-image upload control and preview."
  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :label, :string, default: "Image URL"
  attr :value, :any, default: nil
  attr :upload, :any, required: true
  attr :placeholder, :string, default: "https://example.com/photo.jpg"

  attr :hint, :string,
    default: "Paste an image URL or upload a JPEG, PNG, or WebP image from this device."

  def image_upload_field(assigns) do
    ~H"""
    <div>
      <label for={@id} class="block text-[0.8125rem] font-medium">{@label}</label>
      <div class="mt-1.5 flex flex-wrap items-start gap-2">
        <input
          id={@id}
          type="url"
          name={@name}
          value={@value}
          placeholder={@placeholder}
          class="input input-bordered min-w-0 flex-1"
        />
        <label class="btn btn-outline btn-sm cursor-pointer">
          <.icon name="hero-arrow-up-tray" class="size-4" />
          <span>Upload image</span>
          <.live_file_input upload={@upload} class="sr-only" />
        </label>
      </div>
      <p class="mt-1 text-xs muted">{@hint}</p>
      <p :for={error <- upload_errors(@upload)} class="mt-1 text-sm text-error">
        {MiseWeb.Uploads.error_message(error)}
      </p>
      <ul :if={@upload.entries != []} class="mt-2 space-y-2">
        <li
          :for={entry <- @upload.entries}
          class="flex items-center gap-3 rounded-field border border-base-200 bg-base-200/30 p-2 text-sm"
        >
          <.live_img_preview entry={entry} class="size-16 rounded-field object-cover" />
          <div class="min-w-0 flex-1">
            <p class="truncate font-medium">{entry.client_name}</p>
            <p class="text-xs muted">{MiseWeb.Uploads.progress(entry)}% uploaded</p>
          </div>
        </li>
      </ul>
      <p :if={@value not in [nil, ""] and @upload.entries == []} class="mt-2">
        <img src={@value} alt="" class="h-28 max-w-full rounded-field object-cover" />
      </p>
    </div>
    """
  end

  @doc "An index-card section with an optional title and actions."
  attr :id, :string, default: nil
  attr :title, :string, default: nil
  attr :subtitle, :string, default: nil
  attr :class, :any, default: nil
  attr :rest, :global
  slot :actions
  slot :inner_block, required: true

  def section_card(assigns) do
    ~H"""
    <section id={@id} class={["index-card p-4 sm:p-5", @class]} {@rest}>
      <div
        :if={@title || @actions != []}
        class="mb-3 flex flex-wrap items-start justify-between gap-2"
      >
        <div class="min-w-0">
          <h2 :if={@title} class="font-display text-lg font-semibold">{@title}</h2>
          <p :if={@subtitle} class="text-sm muted">{@subtitle}</p>
        </div>
        <div :if={@actions != []} class="flex flex-wrap items-center gap-2">
          {render_slot(@actions)}
        </div>
      </div>
      {render_slot(@inner_block)}
    </section>
    """
  end

  @doc "A calm empty state with an optional action."
  attr :icon, :string, default: "hero-sparkles"
  attr :title, :string, required: true
  attr :class, :any, default: nil
  slot :inner_block
  slot :action

  def empty_state(assigns) do
    ~H"""
    <div class={["flex flex-col items-center gap-3 px-4 py-10 text-center", @class]}>
      <span class="grid size-12 place-items-center rounded-full bg-base-200 text-base-content/60">
        <.icon name={@icon} class="size-6" />
      </span>
      <div class="space-y-1">
        <p class="font-display text-lg font-semibold">{@title}</p>
        <div :if={@inner_block != []} class="text-sm muted">{render_slot(@inner_block)}</div>
      </div>
      <div :if={@action != []}>{render_slot(@action)}</div>
    </div>
    """
  end

  @doc "A horizontal filter/action toolbar."
  attr :label, :string, default: "Filters"
  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def toolbar(assigns) do
    ~H"""
    <div
      class={["flex flex-wrap items-center gap-2", @class]}
      role="group"
      aria-label={@label}
      {@rest}
    >
      {render_slot(@inner_block)}
    </div>
    """
  end

  @doc "A small status badge."
  attr :tone, :atom,
    default: :neutral,
    values: [:neutral, :primary, :success, :warning, :info, :muted, :none]

  attr :class, :any, default: nil
  slot :inner_block, required: true

  def badge(assigns) do
    ~H"""
    <span class={["badge badge-sm whitespace-nowrap", tone_class(@tone), @class]}>
      {render_slot(@inner_block)}
    </span>
    """
  end

  @doc "A button that copies a recipe's public URL with client-side feedback."
  attr :id, :string, required: true
  attr :url, :string, required: true
  attr :class, :any, default: "btn btn-outline btn-sm"

  def share_link_button(assigns) do
    ~H"""
    <button
      id={@id}
      type="button"
      class={@class}
      phx-hook="CopyLink"
      data-copy-url={@url}
      aria-label="Copy public recipe link"
      title="Copy public recipe link"
    >
      <.icon name="hero-share" class="size-4" />
      <span data-copy-label aria-live="polite">Share</span>
    </button>
    """
  end

  @doc "Gentle color classes for meal-tag badges."
  def meal_tag_class(tag) do
    case meal_tag_atom(tag) do
      :meal_breakfast ->
        "border-amber-200 bg-amber-100 text-amber-900 dark:border-amber-700/60 dark:bg-amber-900/30 dark:text-amber-100"

      :meal_lunch ->
        "border-emerald-200 bg-emerald-100 text-emerald-900 dark:border-emerald-700/60 dark:bg-emerald-900/30 dark:text-emerald-100"

      :meal_dinner ->
        "border-sky-200 bg-sky-100 text-sky-900 dark:border-sky-700/60 dark:bg-sky-950/40 dark:text-sky-100"

      :meal_snacks ->
        "border-rose-200 bg-rose-100 text-rose-900 dark:border-rose-700/60 dark:bg-rose-900/30 dark:text-rose-100"

      _other ->
        "border-base-300 bg-base-200 text-base-content"
    end
  end

  defp meal_tag_atom("breakfast"), do: :meal_breakfast
  defp meal_tag_atom("lunch"), do: :meal_lunch
  defp meal_tag_atom("dinner"), do: :meal_dinner
  defp meal_tag_atom("snacks"), do: :meal_snacks
  defp meal_tag_atom("snack"), do: :meal_snacks
  defp meal_tag_atom(tag), do: tag

  defp tone_class(:none), do: ""
  defp tone_class(:primary), do: "badge-primary"
  defp tone_class(:success), do: "badge-success"
  defp tone_class(:warning), do: "badge-warning"
  defp tone_class(:info), do: "badge-info"
  defp tone_class(:muted), do: "badge-ghost text-base-content/60"
  defp tone_class(_tone), do: "badge-ghost"

  @doc "A label/value statistic, used on the dashboard and plan summaries."
  attr :label, :string, required: true
  attr :value, :any, required: true
  attr :hint, :string, default: nil
  attr :tone, :atom, default: :neutral

  def stat(assigns) do
    ~H"""
    <div class="space-y-0.5">
      <p class="eyebrow">{@label}</p>
      <p class={["font-display text-xl font-semibold", tone_text(@tone)]}>{@value}</p>
      <p :if={@hint} class="text-xs muted">{@hint}</p>
    </div>
    """
  end

  defp tone_text(:warning), do: "text-warning"
  defp tone_text(:success), do: "text-success"
  defp tone_text(:primary), do: "text-primary"
  defp tone_text(_tone), do: nil

  @doc """
  A labeled field wrapper for controls not rendered by `input/1`.

  The label is programmatically associated with `for`, which must match the
  control id.
  """
  attr :for, :string, required: true
  attr :label, :string, required: true
  attr :hint, :string, default: nil
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def field(assigns) do
    ~H"""
    <div class={["space-y-1.5", @class]}>
      <label for={@for} class="block text-[0.8125rem] font-medium">{@label}</label>
      {render_slot(@inner_block)}
      <p :if={@hint} class="text-xs muted">{@hint}</p>
    </div>
    """
  end

  @doc "An explicitly labeled checkbox with helper text."
  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :label, :string, required: true
  attr :checked, :boolean, default: false
  attr :value, :string, default: "true"
  attr :hint, :string, default: nil
  attr :rest, :global, include: ~w(disabled required phx-change phx-click)

  def checkbox_field(assigns) do
    ~H"""
    <div class="space-y-1">
      <!-- The hidden false value must come first: the checkbox's "true" then
           wins the last-value merge when it is checked. -->
      <input :if={@value == "true"} type="hidden" name={@name} value="false" />
      <label
        for={@id}
        class="flex min-h-11 cursor-pointer items-center gap-3 rounded-field px-1 py-1.5 hover:bg-base-200"
      >
        <input
          type="checkbox"
          id={@id}
          name={@name}
          value={@value}
          checked={@checked}
          class="checkbox checkbox-sm"
          {@rest}
        />
        <span class="min-w-0 text-sm font-medium">{@label}</span>
      </label>
      <p :if={@hint} class="pl-9 text-xs muted">{@hint}</p>
    </div>
    """
  end

  @doc """
  A Nutrition Facts panel-shaped form block.

  The layout follows the US label order: servings per container, serving size,
  calories, then the main macro rows with indented sub-nutrients. Values are
  entered per serving and converted to per-100g by the caller.
  """
  attr :values, :map, required: true
  attr :default_unit, :string, default: nil
  attr :class, :any, default: nil

  def nutrition_facts(assigns) do
    ~H"""
    <fieldset class={[
      "min-w-0 w-full rounded-box border-2 border-base-content/80 bg-base-100 p-4 text-base-content",
      @class
    ]}>
      <legend class="sr-only">Nutrition Facts</legend>
      <p class="font-display text-2xl font-black tracking-tight sm:text-3xl">Nutrition Facts</p>

      <div class="mt-2 border-b-8 border-base-content pb-2">
        <.label_value label="Servings per container">
          <input
            type="number"
            step="0.1"
            min="0"
            inputmode="decimal"
            name="ingredient[servings_per_container]"
            value={@values["servings_per_container"]}
            class="w-20 shrink-0 border-0 border-b border-base-content/30 bg-transparent px-1 py-0 text-right font-semibold focus:border-primary focus:outline-none"
            aria-label="Servings per container"
          />
        </.label_value>

        <.label_value label="Serving size">
          <span class="flex min-w-0 flex-wrap items-baseline justify-end gap-1">
            <input
              type="number"
              step="0.1"
              min="0"
              inputmode="decimal"
              name="ingredient[serving_units]"
              value={@values["serving_units"]}
              class="w-16 shrink-0 border-0 border-b border-base-content/30 bg-transparent px-1 py-0 text-right font-semibold focus:border-primary focus:outline-none"
              aria-label="Units per serving"
            />
            <span class="text-sm font-semibold">{@default_unit || "unit"}</span>
            <span class="text-sm">(</span>
            <input
              type="number"
              step="0.1"
              min="0"
              inputmode="decimal"
              name="ingredient[serving_size_g]"
              value={@values["serving_size_g"]}
              class="w-20 shrink-0 border-0 border-b border-base-content/30 bg-transparent px-1 py-0 text-right font-semibold focus:border-primary focus:outline-none"
              aria-label="Serving size in grams"
            />
            <span class="text-sm font-semibold">g)</span>
          </span>
        </.label_value>
      </div>

      <p class="mt-2 text-xs font-bold uppercase tracking-wide">Amount per serving</p>

      <div class="flex min-w-0 flex-wrap items-baseline justify-between gap-2 border-b-8 border-base-content py-1">
        <span class="font-display text-xl font-bold">Calories</span>
        <input
          type="number"
          step="0.1"
          min="0"
          inputmode="decimal"
          name="ingredient[kcal_per_serving]"
          value={@values["kcal"]}
          class="w-32 border-0 bg-transparent px-1 py-0 text-right font-display text-2xl font-black focus:outline-none"
          aria-label="Calories per serving"
        />
      </div>

      <div class="divide-y divide-base-content/25">
        <.nutrient_row
          label="Total Fat"
          field="fat_g_per_serving"
          value={@values["fat_g"]}
          suffix="g"
        />
        <.nutrient_row
          label="Saturated Fat"
          field="saturated_fat_g_per_serving"
          value={@values["saturated_fat_g"]}
          suffix="g"
          indent
        />
        <.nutrient_row
          label="Trans Fat"
          field="trans_fat_g_per_serving"
          value={@values["trans_fat_g"]}
          suffix="g"
          indent
        />
        <.nutrient_row
          label="Cholesterol"
          field="cholesterol_mg_per_serving"
          value={@values["cholesterol_mg"]}
          suffix="mg"
        />
        <.nutrient_row
          label="Sodium"
          field="sodium_mg_per_serving"
          value={@values["sodium_mg"]}
          suffix="mg"
        />
        <.nutrient_row
          label="Total Carbohydrate"
          field="carbs_g_per_serving"
          value={@values["carbs_g"]}
          suffix="g"
        />
        <.nutrient_row
          label="Dietary Fiber"
          field="fiber_g_per_serving"
          value={@values["fiber_g"]}
          suffix="g"
          indent
        />
        <.nutrient_row
          label="Total Sugars"
          field="sugars_g_per_serving"
          value={@values["sugars_g"]}
          suffix="g"
          indent
        />
        <.nutrient_row
          label="Includes Added Sugars"
          field="added_sugars_g_per_serving"
          value={@values["added_sugars_g"]}
          suffix="g"
          indent
        />
        <.nutrient_row
          label="Protein"
          field="protein_g_per_serving"
          value={@values["protein_g"]}
          suffix="g"
        />
      </div>

      <p class="mt-3 border-t border-base-content/30 pt-2 text-xs opacity-60">
        Per-serving values are converted to per-100g on save. Servings per container
        derives container weight when grams per unit is blank.
      </p>
    </fieldset>
    """
  end

  attr :label, :string, required: true
  slot :inner_block, required: true

  defp label_value(assigns) do
    ~H"""
    <div class="flex min-w-0 flex-wrap items-baseline justify-between gap-2 py-0.5">
      <span class="text-sm font-semibold">{@label}</span>
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :label, :string, required: true
  attr :field, :string, required: true
  attr :value, :any, default: nil
  attr :suffix, :string, default: nil
  attr :indent, :boolean, default: false

  defp nutrient_row(assigns) do
    ~H"""
    <div class={[
      "flex min-w-0 flex-wrap items-baseline justify-between gap-2 py-1",
      @indent && "pl-4"
    ]}>
      <span class={["min-w-0 text-sm", if(@indent, do: "font-normal", else: "font-bold")]}>
        {@label}
      </span>
      <span class="flex shrink-0 items-baseline gap-1">
        <input
          type="number"
          step="0.1"
          min="0"
          inputmode="decimal"
          name={"ingredient[#{@field}]"}
          value={@value}
          class="w-20 border-0 border-b border-base-content/30 bg-transparent px-1 py-0 text-right text-sm font-semibold focus:border-primary focus:outline-none"
          aria-label={@label}
        />
        <span class="text-sm font-semibold">{@suffix}</span>
      </span>
    </div>
    """
  end

  @doc "A modal drawer. Open it with `open_drawer/2` and close with `close_drawer/2`."
  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :class, :any, default: nil
  attr :close_event, :string, default: nil
  slot :inner_block, required: true
  slot :footer

  def drawer(assigns) do
    ~H"""
    <dialog
      id={@id}
      class="modal overscroll-contain"
      aria-labelledby={"#{@id}-title"}
      phx-mounted={JS.ignore_attributes("open")}
      phx-hook={@close_event && "DialogClose"}
      data-close-event={@close_event}
    >
      <div class={[
        "modal-box flex max-h-[min(85dvh,calc(100dvh_-_2rem))] w-[min(38rem,calc(100vw_-_2rem))] flex-col overflow-hidden p-0",
        @class
      ]}>
        <div class="flex shrink-0 items-center justify-between gap-3 border-b border-base-300 px-5 py-3">
          <h2 id={"#{@id}-title"} class="font-display text-lg font-semibold">{@title}</h2>
          <button
            type="button"
            class="btn btn-ghost btn-circle btn-sm"
            phx-click={close_drawer(@id)}
            aria-label="Close"
          >
            <.icon name="hero-x-mark" class="size-5" />
          </button>
        </div>
        <div class="min-h-0 flex-1 overflow-y-auto overscroll-contain p-5">
          {render_slot(@inner_block)}
        </div>
        <div :if={@footer != []} class="shrink-0 border-t border-base-300 px-5 py-3">
          {render_slot(@footer)}
        </div>
      </div>
      <form method="dialog" class="modal-backdrop">
        <button aria-label="Close">close</button>
      </form>
    </dialog>
    """
  end

  @doc """
  Opens a `<dialog>` drawer modally in the next frame (no server round-trip).

  Phoenix's `JS.show/2` does not call `showModal/0`, so a tiny client bridge
  does it. This keeps the backdrop, focus trap and Escape behavior native.
  """
  def open_drawer(id) when is_binary(id), do: open_drawer(%JS{}, id)

  def open_drawer(js, id) do
    JS.dispatch(js, "phx:open-dialog", detail: %{id: id})
  end

  def close_drawer(id) when is_binary(id), do: close_drawer(%JS{}, id)
  def close_drawer(js, id), do: JS.dispatch(js, "phx:close-dialog", detail: %{id: id})

  @doc """
  A button that asks before acting. `data-confirm` is handled by LiveView for
  `phx-click` and by phoenix_html for form submissions.
  """
  attr :message, :string, required: true
  attr :class, :any, default: "btn btn-error btn-outline btn-sm"
  attr :type, :string, default: "button"
  attr :rest, :global, include: ~w(name value phx-click disabled)
  slot :inner_block, required: true

  def confirm(assigns) do
    ~H"""
    <button type={@type} data-confirm={@message} class={@class} {@rest}>
      {render_slot(@inner_block)}
    </button>
    """
  end

  ## JS Commands

  def show(js \\ %JS{}, selector) do
    JS.show(js,
      to: selector,
      time: 300,
      transition:
        {"transition-all ease-out duration-300",
         "opacity-0 translate-y-4 sm:translate-y-0 sm:scale-95",
         "opacity-100 translate-y-0 sm:scale-100"}
    )
  end

  def hide(js \\ %JS{}, selector) do
    JS.hide(js,
      to: selector,
      time: 200,
      transition:
        {"transition-all ease-in duration-200", "opacity-100 translate-y-0 sm:scale-100",
         "opacity-0 translate-y-4 sm:translate-y-0 sm:scale-95"}
    )
  end

  @doc """
  Translates an error message using gettext.
  """
  def translate_error({msg, opts}) do
    # When using gettext, we typically pass the strings we want
    # to translate as a static argument:
    #
    #     # Translate the number of files with plural rules
    #     dngettext("errors", "1 file", "%{count} files", count)
    #
    # However the error messages in our forms and APIs are generated
    # dynamically, so we need to translate them by calling Gettext
    # with our gettext backend as first argument. Translations are
    # available in the errors.po file (as we use the "errors" domain).
    if count = opts[:count] do
      Gettext.dngettext(MiseWeb.Gettext, "errors", msg, msg, count, opts)
    else
      Gettext.dgettext(MiseWeb.Gettext, "errors", msg, opts)
    end
  end

  @doc """
  Translates the errors for a field from a keyword list of errors.
  """
  def translate_errors(errors, field) when is_list(errors) do
    for {^field, {msg, opts}} <- errors, do: translate_error({msg, opts})
  end
end
