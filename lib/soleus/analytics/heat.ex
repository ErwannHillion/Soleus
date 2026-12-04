defmodule Soleus.Analytics.Heat do
  @moduledoc """
  Le cout de la chaleur sur l'allure.

  La regle employee est celle de Mark Hadley, la plus repandue en course a
  pied : on additionne la temperature et le point de rosee, **en degres
  Fahrenheit**, et la somme donne le ralentissement attendu a effort egal.

  | somme     | ralentissement |
  |-----------|----------------|
  | 100 ou -  | aucun          |
  | 101 – 110 | 0 a 0,5 %      |
  | 111 – 120 | 0,5 a 1 %      |
  | 121 – 130 | 1 a 2 %        |
  | 131 – 140 | 2 a 3 %        |
  | 141 – 150 | 3 a 4,5 %      |
  | 151 – 160 | 4,5 a 6 %      |
  | 161 – 170 | 6 a 8 %        |
  | 171 – 180 | 8 a 10 %       |
  | au-dela   | effort dur deconseille |

  Le point de rosee plutot que l'humidite relative : c'est lui qui dit si la
  sueur peut s'evaporer, donc si le corps peut se refroidir. Une humidite de
  90 % a 8 °C ne coute rien ; un point de rosee de 20 °C coute toujours.

  Entre deux bornes, le ralentissement est interpole lineairement. Au-dela de
  180, il reste plafonne a 10 % et la lecture le signale : la table ne
  prevoit plus rien, parce qu'on ne court plus fort par ce temps.
  """

  @table [
    {100.0, 0.0},
    {110.0, 0.005},
    {120.0, 0.01},
    {130.0, 0.02},
    {140.0, 0.03},
    {150.0, 0.045},
    {160.0, 0.06},
    {170.0, 0.08},
    {180.0, 0.10}
  ]

  @doc """
  Ralentissement attendu, en fraction de l'allure, ou `nil` sans mesure.

      iex> Soleus.Analytics.Heat.penalty(10.0, 5.0)
      0.0
      iex> Soleus.Analytics.Heat.penalty(25.0, 18.0) |> Float.round(4)
      0.0321
  """
  @spec penalty(number() | nil, number() | nil) :: float() | nil
  def penalty(temp_c, dew_point_c) when is_number(temp_c) and is_number(dew_point_c) do
    interpolate(fahrenheit(temp_c) + fahrenheit(dew_point_c))
  end

  def penalty(_temp_c, _dew_point_c), do: nil

  @doc "La somme de Hadley, en degres Fahrenheit."
  @spec index(number(), number()) :: float()
  def index(temp_c, dew_point_c), do: fahrenheit(temp_c) + fahrenheit(dew_point_c)

  defp fahrenheit(celsius), do: celsius * 9 / 5 + 32

  defp interpolate(sum) when sum <= 100, do: 0.0
  defp interpolate(sum) when sum >= 180, do: 0.10

  defp interpolate(sum) do
    [{x0, y0}, {x1, y1}] =
      @table
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.find(fn [{low, _}, {high, _}] -> sum > low and sum <= high end)

    y0 + (y1 - y0) * (sum - x0) / (x1 - x0)
  end

  @doc """
  Vitesse equivalente par temps frais : ce que l'allure aurait ete sans le
  cout de la chaleur.

      iex> Soleus.Analytics.Heat.cool_speed(3.0, 0.02)
      3.06
  """
  @spec cool_speed(number(), number() | nil) :: float()
  def cool_speed(speed, penalty) when is_number(penalty), do: speed * (1 + penalty)
  def cool_speed(speed, _penalty), do: speed * 1.0

  @doc "Lecture en clair d'un ralentissement."
  @spec explain(float() | nil, number() | nil) :: String.t()
  def explain(nil, _sum), do: "Conditions inconnues"
  def explain(_penalty, sum) when is_number(sum) and sum > 180, do: "Trop chaud pour courir fort"
  def explain(penalty, _sum) when penalty == 0, do: "Sans effet sur l'allure"
  def explain(penalty, _sum) when penalty < 0.01, do: "Effet negligeable"
  def explain(penalty, _sum) when penalty < 0.03, do: "Chaleur sensible"
  def explain(_penalty, _sum), do: "Chaleur penalisante"
end
