defmodule App.Vault do
  @moduledoc "Authenticated credential encryption using OTP AES-256-GCM."

  # Preserve the existing Cloak 1.1.4 GCM envelope so previously saved
  # credentials remain readable with the same key, without a database migration.
  @header <<1, 10, "AES.GCM.V1">>
  @aad "AES256GCM"

  def encrypt(plaintext) when is_binary(plaintext) do
    iv = :crypto.strong_rand_bytes(16)

    {ciphertext, tag} =
      :crypto.crypto_one_time_aead(:aes_256_gcm, key(), iv, plaintext, @aad, true)

    {:ok, @header <> iv <> tag <> ciphertext}
  rescue
    _ -> {:error, RuntimeError.exception("Credential encryption failed")}
  end

  def encrypt(_), do: {:error, RuntimeError.exception("Credential encryption failed")}

  def decrypt(<<@header, iv::binary-size(16), tag::binary-size(16), ciphertext::binary>>) do
    case :crypto.crypto_one_time_aead(:aes_256_gcm, key(), iv, ciphertext, @aad, tag, false) do
      plaintext when is_binary(plaintext) -> {:ok, plaintext}
      :error -> decryption_error()
    end
  rescue
    _ -> decryption_error()
  end

  def decrypt(_), do: decryption_error()

  def encrypt!(plaintext) do
    case encrypt(plaintext) do
      {:ok, ciphertext} -> ciphertext
      {:error, error} -> raise error
    end
  end

  def decrypt!(ciphertext) do
    case decrypt(ciphertext) do
      {:ok, plaintext} -> plaintext
      {:error, error} -> raise error
    end
  end

  defp key, do: Application.fetch_env!(:app, __MODULE__) |> Keyword.fetch!(:key)

  defp decryption_error, do: {:error, RuntimeError.exception("Credential authentication failed")}
end
