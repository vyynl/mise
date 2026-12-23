defmodule MiseWeb.Uploads do
  @moduledoc """
  Shared image upload handling for recipe images and cookbook covers.

  Uploaded files are stored under `priv/static/uploads/<folder>` and served as
  `/uploads/<folder>/<uuid>.<ext>`; the source is copied with a generated name
  and validated by the LiveView upload allowlist.
  """

  @accept ~w(.jpg .jpeg .png .webp image/jpeg image/png image/webp)

  @doc "Allowlist options for a single image upload."
  def image_options do
    [accept: @accept, max_entries: 1, max_file_size: 8_000_000]
  end

  @doc "Stores the first consumed image for `key` under `folder` and returns its URL."
  def consume_image(socket, key, folder) do
    socket
    |> Phoenix.LiveView.consume_uploaded_entries(key, fn %{path: path}, entry ->
      {:ok, store_image(path, entry, folder)}
    end)
    |> List.first()
  end

  @doc "Copies an uploaded image into the static uploads directory."
  def store_image(path, entry, folder) do
    directory = Path.join([:code.priv_dir(:mise), "static", "uploads", folder])
    File.mkdir_p!(directory)

    extension = image_extension(entry)
    filename = "#{Ecto.UUID.generate()}#{extension}"
    File.cp!(path, Path.join(directory, filename))

    "/uploads/#{folder}/#{filename}"
  end

  @doc "Upload progress percentage (0-100)."
  def progress(%{progress: progress}) when is_integer(progress), do: progress
  def progress(_entry), do: 0

  @doc "User-facing message for a rejected upload entry."
  def error_message(:too_large), do: "That image is too large (maximum 8 MB)."
  def error_message(:not_accepted), do: "Choose a JPEG, PNG, or WebP image."
  def error_message(:too_many_files), do: "Choose one image at a time."
  def error_message(_error), do: "That image could not be uploaded."

  defp image_extension(%{client_name: name, client_type: type}) do
    extension = name |> to_string() |> Path.extname() |> String.downcase()

    if extension in ~w(.jpg .jpeg .png .webp) do
      extension
    else
      case type do
        "image/jpeg" -> ".jpg"
        "image/png" -> ".png"
        "image/webp" -> ".webp"
        _other -> ".jpg"
      end
    end
  end
end
