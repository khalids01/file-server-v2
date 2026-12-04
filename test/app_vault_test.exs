defmodule App.VaultTest do
  use ExUnit.Case, async: false

  # Captured from Cloak 1.1.4 with the public fixture key <<0, 1, ..., 31>>.
  @old_empty "AQpBRVMuR0NNLlYx91f3VkUEPaZZcti4QGSCEl59+fUoLRbxA5xQxZlRaoY="
  @old_credentials "AQpBRVMuR0NNLlYxSKCbP8Sg91eOeVh6pKN3qyhCyCnpSeoVPCudkH2xMTswClts4AxylDygCZ65PilKYs+1/tnEwZoQHQYFjCa1wZMTmuGE6sA+delhClXda2Gdr4Y0pa8k9GSqWx15FlrjyEtCIW6Xwg=="
  @old_ctr "AQpBRVMuQ1RSLlYxjelAwbf0FXvi93JC5k3Tp+yQvCQE2F9jwUKK9J3v"
  @plaintext ~s({"access_key_id":"fixture-access","secret_access_key":"fixture-secret"})

  setup do
    previous = Application.fetch_env!(:app, App.Vault)
    Application.put_env(:app, App.Vault, key: :binary.list_to_bin(Enum.to_list(0..31)))
    on_exit(fn -> Application.put_env(:app, App.Vault, previous) end)
    :ok
  end

  test "decrypts credentials and empty ciphertext written by Cloak 1.1.4" do
    assert App.Vault.decrypt!(Base.decode64!(@old_credentials)) == @plaintext
    assert App.Vault.decrypt!(Base.decode64!(@old_empty)) == ""
  end

  test "encrypts with a fresh IV and authenticates round trips including empty values" do
    for plaintext <- ["", "storage-credential", @plaintext, "unicode-秘密"] do
      first = App.Vault.encrypt!(plaintext)
      second = App.Vault.encrypt!(plaintext)
      refute first == second

      assert <<1, 10, "AES.GCM.V1", _iv::binary-size(16), _tag::binary-size(16), _::binary>> =
               first

      assert App.Vault.decrypt!(first) == plaintext
      assert App.Vault.decrypt!(second) == plaintext
    end
  end

  test "rejects every single-byte modification of an existing GCM credential" do
    ciphertext = Base.decode64!(@old_credentials)

    for index <- 0..(byte_size(ciphertext) - 1) do
      <<prefix::binary-size(^index), byte, suffix::binary>> = ciphertext

      assert {:error, %RuntimeError{}} =
               App.Vault.decrypt(prefix <> <<Bitwise.bxor(byte, 1)>> <> suffix)
    end
  end

  test "rejects truncation, unknown formats, CTR ciphertext and non-binary input" do
    ciphertext = Base.decode64!(@old_credentials)

    for size <- 0..43 do
      assert {:error, %RuntimeError{}} = App.Vault.decrypt(binary_part(ciphertext, 0, size))
    end

    for invalid <- [nil, :error, 123, "plaintext", Base.decode64!(@old_ctr)] do
      assert {:error, %RuntimeError{}} = App.Vault.decrypt(invalid)
    end

    assert_raise RuntimeError, fn -> App.Vault.decrypt!("invalid") end
    assert {:error, %RuntimeError{}} = App.Vault.encrypt(nil)
  end

  test "wrong keys and invalid key lengths never return plaintext" do
    Application.put_env(:app, App.Vault, key: :binary.copy(<<0>>, 32))
    assert {:error, %RuntimeError{}} = App.Vault.decrypt(Base.decode64!(@old_credentials))
    Application.put_env(:app, App.Vault, key: <<0>>)
    assert {:error, %RuntimeError{}} = App.Vault.encrypt("fixture-secret")
    assert {:error, %RuntimeError{}} = App.Vault.decrypt(Base.decode64!(@old_credentials))
  end
end
