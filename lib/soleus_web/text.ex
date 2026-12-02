defmodule SoleusWeb.Text do
  @moduledoc """
  Petites regles d'ecriture partagees par les vues.
  """

  @doc """
  Un nombre suivi du nom accorde : « 1 sortie », « 0 sortie », « 3 sorties ».

  Le francais met le singulier sous 2. Sans pluriel explicite, seul le premier
  mot prend un `s` : « sortie en endurance » devient « sorties en endurance ».
  Un groupe dont plusieurs mots s'accordent passe son pluriel en entier.

      iex> SoleusWeb.Text.count(1, "sortie")
      "1 sortie"

      iex> SoleusWeb.Text.count(3, "sortie en endurance")
      "3 sorties en endurance"

      iex> SoleusWeb.Text.count(2, "sortie tracee", "sorties tracees")
      "2 sorties tracees"
  """
  @spec count(number(), String.t(), String.t() | nil) :: String.t()
  def count(n, singular, plural \\ nil)

  def count(n, singular, _plural) when n < 2, do: "#{n} #{singular}"
  def count(n, _singular, plural) when is_binary(plural), do: "#{n} #{plural}"

  def count(n, singular, nil) do
    case String.split(singular, " ", parts: 2) do
      [word, rest] -> "#{n} #{pluralize(word)} #{rest}"
      [word] -> "#{n} #{pluralize(word)}"
    end
  end

  defp pluralize(word) do
    if String.ends_with?(word, ["s", "x"]), do: word, else: word <> "s"
  end
end
