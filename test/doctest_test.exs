defmodule FiscalFlow.DoctestTest do
  use ExUnit.Case, async: true

  doctest FiscalFlow
  doctest FiscalFlow.Formula
  doctest FiscalFlow.Path
end
