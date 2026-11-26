# Windows 11 Boot Logo (`change_logo`)

Altere o logo de inicialização do Windows (UEFI BGRT) para o **logo branco minimalista do Windows 11 com fundo preto puro (`#000000`)** em apenas um comando — de forma totalmente automatizada, segura e reversível.

🌐 **Página Web:** https://atiliodev.github.io/change_logo/

![Prévia do Splash Screen Windows 11](splash-preview.png)

---

## ⚡ Como Aplicar em 1 Comando

Abra o **PowerShell** (ou Terminal) e execute:

```powershell
irm https://raw.githubusercontent.com/atiliodev/change_logo/main/install.ps1 | iex
```

Ou pressione **`Win + R`** e cole:

```cmd
powershell -ep bypass -c "irm https://raw.githubusercontent.com/atiliodev/change_logo/main/install.ps1 | iex"
```

> **Prefere clicar 2 vezes?** Baixe o arquivo [`Aplicar_Logo.bat`](https://raw.githubusercontent.com/atiliodev/change_logo/main/Aplicar_Logo.bat) e dê um duplo clique — ele solicita permissão de Administrador e faz tudo automaticamente.

---

## ↩️ Restaurar o Boot Original do Windows

Para desfazer e restaurar exatamente o bootloader original da fabricante/Windows:

```powershell
irm https://raw.githubusercontent.com/atiliodev/change_logo/main/restore.ps1 | iex
```

Ou execute [`Restaurar_Logo.bat`](https://raw.githubusercontent.com/atiliodev/change_logo/main/Restaurar_Logo.bat).

---

## ✅ Requisitos e Segurança

- **Windows 10 / 11 64-bit (x64)** instalado em modo **UEFI (GPT)**.
- **Secure Boot desativado** na BIOS/UEFI (requisito do HackBGRT v2.6.0 — o script verifica e alerta automaticamente antes de modificar qualquer arquivo).
- **Backup idempotente:** salva automaticamente uma cópia intacta do `bootmgfw.efi` original em `bootmgfw-original.efi` sem sobrescrevê-la em execuções futuras.
- **Compatível com qualquer tela:** usa o modo `1366x768` exato em telas 1366×768 e `resolution=0x0` (resolução nativa máxima do UEFI GOP) com logo centralizado em telas Full HD, QHD ou 4K.

---

## 🎨 Usar uma Imagem Personalizada (Opcional)

Você também pode usar sua própria imagem (`.bmp`, `.png` ou `.jpg`):

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/atiliodev/change_logo/main/install.ps1))) -ImagePath "C:\caminho\para\meu_logo.png"
```

---

## 📁 Arquivos do Projeto

| Arquivo | Função |
| --- | --- |
| `install.ps1` | Instalador completo (web e local) com verificações UEFI/Secure Boot/BitLocker, BCD e deploy na partição EFI |
| `restore.ps1` | Rollback completo para o bootloader original do Windows |
| `PadronizarImagem.ps1` | Utilitário para converter/padronizar qualquer imagem em BMP 24-bit sem compressão (`#000000`) |
| `Aplicar_Logo.bat` | Atalho de duplo clique (funciona tanto avulso pela web quanto offline) |
| `Restaurar_Logo.bat` | Atalho de duplo clique para restaurar o boot original |
| `bootx64.efi` | Binário HackBGRT v2.6.0 (UEFI x64) |
| `splash.bmp` | Logo branco do Windows 11 com fundo preto (`1366x768`, 24-bit BMP sem compressão) |
| `config.txt` | Configuração ASCII pura (sem BOM) do HackBGRT |
| `index.html` | Página web interativa com prévia do boot e cópia em 1 clique |
