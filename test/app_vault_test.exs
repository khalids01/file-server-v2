defmodule App.VaultTest do
  use ExUnit.Case, async: true

  test "only authenticated GCM ciphers are configured; CTR ciphertext is rejected" do
    ciphers = Application.fetch_env!(:app, App.Vault) |> Keyword.fetch!(:ciphers)
    modules = Enum.map(ciphers, fn {_, {module, _}} -> module end)
    assert Enum.uniq(modules) == [Cloak.Ciphers.AES.GCM]

    {:ok, ciphertext} =
      Cloak.Ciphers.AES.CTR.encrypt("fixture-secret",
        key: :crypto.strong_rand_bytes(32),
        tag: "AES.CTR.V1"
      )

    assert {:error, _} = App.Vault.decrypt(ciphertext)
  end

  test "encrypts, decrypts, and detects modified ciphertext" do
    plaintext = "storage-credential"
    ciphertext = App.Vault.encrypt!(plaintext)
    refute ciphertext == plaintext
    assert App.Vault.decrypt!(ciphertext) == plaintext
    size = byte_size(ciphertext) - 1
    <<prefix::binary-size(^size), last>> = ciphertext
    tampered = prefix <> <<Bitwise.bxor(last, 1)>>
    assert {:error, _} = App.Vault.decrypt(tampered)
    assert_raise RuntimeError, fn -> App.Vault.decrypt!(tampered) end
  end
end
