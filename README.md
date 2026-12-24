# Raio-X Armazenamento

**[Português](#português)** · **[English](#english)**

![Mapa do armazenamento, com um quadrado para cada pasta e arquivo](docs/mapa.png)

---

# Português

App nativo e leve para ver o que ocupa espaço no seu Mac e ir direto até a pasta ou o arquivo no Finder.

- Analisa o disco inteiro, um disco externo ou só uma pasta.
- Mostra um mapa colorido, listas por tamanho, o que cresceu desde a última análise, arquivos esquecidos, duplicados e caches seguros de apagar.
- Só apaga movendo para o Lixo, sempre com a sua confirmação.
- Não usa a internet. Nada do que ele lê sai do seu Mac.
- Não baixa arquivos do iCloud ou de outras nuvens durante a análise.

## Guia de instalação

**Você precisa de:** macOS 14 ou mais novo e das ferramentas de desenvolvimento da Apple, que são gratuitas. O app é montado no seu próprio Mac, em cerca de 1 minuto.

> Testado em um Mac com Apple Silicon e macOS 27. O código compila para Macs com Intel, mas não foi testado neles.

1. **Instale as ferramentas da Apple.** Abra o Terminal e rode o comando abaixo. Se você já tem o Xcode, pule este passo.
   ```bash
   xcode-select --install
   ```
2. **Baixe o projeto.**
   ```bash
   git clone https://github.com/Luiz0604/raio-x-armazenamento.git
   ```
   Se preferir, use o botão verde **Code → Download ZIP** e abra o arquivo.
3. **Entre na pasta e monte o app.**
   ```bash
   cd raio-x-armazenamento
   ```
   ```bash
   zsh build.sh
   ```
   No fim aparece “Pronto” e o caminho do `Raio-X Armazenamento.app`.
4. **Arraste o app para a pasta Aplicativos** e abra.
5. **Libere o Acesso Total ao Disco.** Sem ele, o app funciona, mas não enxerga dados de apps, nuvens, Mail e Lixo.
   1. Na tela inicial do app, clique em **Abrir Ajustes**. O caminho é Ajustes do Sistema → Privacidade e Segurança → Acesso Total ao Disco.
   2. Ative **Raio-X Armazenamento**. Se ele não estiver na lista, adicione com o botão **+**.
   3. Feche o app e abra de novo.

**Para atualizar:** rode `git pull` e `zsh build.sh` na pasta do projeto e troque o app em Aplicativos. O macOS trata cada montagem como um app novo, então remova o item antigo da lista de Acesso Total ao Disco com o botão **–** e adicione o novo.

**Para desinstalar:** apague o app e a pasta `~/Library/Application Support/Raio-X Armazenamento`, onde fica o histórico das análises.

## Guia de uso

### Começando
Na tela inicial, clique em **Analisar** no disco que você quer ver ou em **Analisar só uma pasta…**. Quando a análise termina, as páginas aparecem na barra lateral.

### As páginas

| Página | Para que serve |
|---|---|
| **Visão geral** | Espaço livre, o que ocupa por tipo de arquivo, as pastas mais pesadas e os maiores arquivos. |
| **Mapa** | Cada quadrado é uma pasta ou um arquivo, e a área mostra o tamanho. As cores podem ser por pasta, por tipo de arquivo ou só azul. |
| **Pastas** | Navegue pasta por pasta, em lista ou em mapa. |
| **Maiores arquivos** | Lista com filtros de tipo, tamanho e data. |
| **O que cresceu** | Compara com uma análise anterior e mostra quais pastas cresceram ou diminuíram. Funciona a partir da segunda análise do mesmo disco ou pasta. |
| **Arquivos esquecidos** | Documentos, mídia e compactados grandes que você não abre nem altera há mais de 1, 2, 3 ou 5 anos. |
| **Duplicados** | Arquivos e pastas idênticos, comparados pelo conteúdo inteiro. Sempre sobra pelo menos uma cópia. |
| **Caches seguros** | Cópias temporárias que os apps recriam sozinhos. O cache de um app aberto fica bloqueado. |
| **Limpeza** | Lixo, caches, registros, instaladores, downloads interrompidos, downloads antigos e outros. Os grupos com **Revise antes** pedem mais atenção. |

![O que cresceu desde a última análise](docs/cresceu.png)

### Ir até o item no Finder
Clique no ícone de seta ao lado de qualquer item ou clique nele com o botão direito e escolha **Mostrar no Finder**.

### Apagar com segurança
1. Marque ou selecione os itens.
2. Clique em **Mover para o Lixo…** e confira a lista que aparece.
3. Confirme. Você ainda pode recuperar tudo pelo Lixo.

O espaço só é liberado quando você **esvazia o Lixo**. O app não deixa mover pastas essenciais do macOS.

> **Atenção com pastas sincronizadas** (iCloud, Google Drive, Dropbox): mover um arquivo delas para o Lixo também apaga na nuvem e nos outros aparelhos.

![Duplicados, com a última cópia protegida](docs/duplicados.png)

### Atalhos

| Atalho | Ação |
|---|---|
| ⌘O | Analisar uma pasta |
| ⌘R | Analisar de novo |
| ⌘[ e ⌘] | Voltar e avançar |
| ⌘↑ | Pasta acima |
| Espaço | Visualização rápida, nas listas |
| Duplo clique | Abre a pasta aqui ou mostra o arquivo no Finder |

### Bom saber
- **Os números podem ser diferentes dos do Finder.** O app mede o espaço realmente ocupado no disco. Arquivos que estão só na nuvem contam como zero.
- **“Não identificado”** na Visão geral reúne memória virtual, snapshots do Time Machine e pastas que o macOS não deixou ler.
- **O histórico fica só no seu Mac** e guarda nomes e tamanhos de pastas, nunca o conteúdo. Para apagar, abra **O que cresceu** e use o menu **⋯**.
- **Duplicados** procura arquivos de 1 MB ou mais. Use **Pastas ignoradas** para deixar uma pasta de fora.

## Créditos e licença
Criado por [Luiz0604](https://github.com/Luiz0604) e [Claude](https://claude.com/claude-code), a IA da Anthropic.

Distribuído sob a [licença MIT](LICENSE): você pode usar, modificar e redistribuir, desde que mantenha o aviso com os créditos.

---

# English

A lightweight native app that shows what is taking up space on your Mac and jumps straight to the folder or file in Finder.

- Scans the whole disk, an external drive or a single folder.
- Shows a colour map, lists by size, what grew since the last scan, forgotten files, duplicates and caches that are safe to delete.
- Only deletes by moving items to the Trash, and always asks first.
- Never uses the internet. Nothing it reads leaves your Mac.
- Does not download iCloud or other cloud files while scanning.

> **The app's interface is in Portuguese.** This guide gives the Portuguese label for every page and button you need.

## Installation guide

**You need:** macOS 14 or later and Apple's free developer tools. The app is built on your own Mac, which takes about 1 minute.

> Tested on an Apple Silicon Mac running macOS 27. The code compiles for Intel Macs but has not been tested on one.

1. **Install Apple's tools.** Open Terminal and run the command below. Skip this step if you already have Xcode.
   ```bash
   xcode-select --install
   ```
2. **Download the project.**
   ```bash
   git clone https://github.com/Luiz0604/raio-x-armazenamento.git
   ```
   Or use the green **Code → Download ZIP** button and open the file.
3. **Go to the folder and build the app.**
   ```bash
   cd raio-x-armazenamento
   ```
   ```bash
   zsh build.sh
   ```
   When it finishes, it prints “Pronto” (done) and the path to `Raio-X Armazenamento.app`.
4. **Drag the app to your Applications folder** and open it.
5. **Allow Full Disk Access.** The app works without it, but cannot see app data, cloud folders, Mail or the Trash.
   1. On the app's first screen, click **Abrir Ajustes** (Open Settings). The path is System Settings → Privacy & Security → Full Disk Access.
   2. Turn on **Raio-X Armazenamento**. If it is not in the list, add it with the **+** button.
   3. Quit the app and open it again.

**To update:** run `git pull` and `zsh build.sh` in the project folder, then replace the app in Applications. macOS treats every build as a new app, so remove the old entry from the Full Disk Access list with the **–** button and add the new one.

**To uninstall:** delete the app and the folder `~/Library/Application Support/Raio-X Armazenamento`, which holds the scan history.

## User guide

### Getting started
On the first screen, click **Analisar** (Scan) next to the disk you want to see, or **Analisar só uma pasta…** (Scan a single folder). When the scan finishes, the pages appear in the sidebar.

### The pages

| Page | What it does |
|---|---|
| **Visão geral** (Overview) | Free space, usage by file type, the heaviest folders and the largest files. |
| **Mapa** (Map) | Each square is a folder or file, and its area shows the size. Colours can follow the folder, the file type or plain blue. |
| **Pastas** (Folders) | Browse folder by folder, as a list or a map. |
| **Maiores arquivos** (Largest files) | A list you can filter by type, size and date. |
| **O que cresceu** (What grew) | Compares with an earlier scan and shows which folders grew or shrank. It works from the second scan of the same disk or folder. |
| **Arquivos esquecidos** (Forgotten files) | Large documents, media and archives you have not opened or changed for over 1, 2, 3 or 5 years. |
| **Duplicados** (Duplicates) | Identical files and folders, compared by their full content. At least one copy always stays. |
| **Caches seguros** (Safe caches) | Temporary copies that apps rebuild on their own. The cache of an open app is locked. |
| **Limpeza** (Cleanup) | Trash, caches, logs, installers, interrupted downloads, old downloads and more. Groups marked **Revise antes** (Review first) need extra care. |

![Overview page: usage by file type, heaviest folders and largest files](docs/visao-geral.png)

### Go to an item in Finder
Click the arrow icon next to any item, or right-click it and choose **Mostrar no Finder** (Show in Finder).

### Delete safely
1. Tick or select the items.
2. Click **Mover para o Lixo…** (Move to Trash) and check the list that appears.
3. Confirm. You can still recover everything from the Trash.

Space is only freed when you **empty the Trash**. The app will not move essential macOS folders.

> **Be careful with synced folders** (iCloud, Google Drive, Dropbox): moving a file from them to the Trash also deletes it from the cloud and your other devices.

### Shortcuts

| Shortcut | Action |
|---|---|
| ⌘O | Scan a folder |
| ⌘R | Scan again |
| ⌘[ and ⌘] | Back and forward |
| ⌘↑ | Parent folder |
| Space | Quick Look, in lists |
| Double-click | Opens the folder here, or shows the file in Finder |

### Good to know
- **Numbers may differ from Finder.** The app measures the space actually used on disk. Files that exist only in the cloud count as zero.
- **“Não identificado”** (Unidentified) in the overview covers virtual memory, Time Machine snapshots and folders macOS did not let the app read.
- **The history stays on your Mac.** It stores folder names and sizes, never file contents. To erase it, open **O que cresceu** and use the **⋯** menu.
- **Duplicados** looks at files of 1 MB or more. Use **Pastas ignoradas** (Ignored folders) to leave a folder out.

## Credits and license
Created by [Luiz0604](https://github.com/Luiz0604) and [Claude](https://claude.com/claude-code), Anthropic's AI.

Released under the [MIT License](LICENSE): you may use, modify and redistribute it, as long as you keep the notice with the credits.
