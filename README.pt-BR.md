[English](README.md) · **Português**

# kiyoshi-packages

Repositório apt com os programas do Kiyoshi, o XLibre (stable e beta) e as
bibliotecas de que eles precisam para rodar em sistemas mais antigos. Tudo é
compilado no GitHub para cada alvo, assinado e servido pelo GitHub Pages.

## Sistemas suportados

| Sistema | Suite |
|---|---|
| Ubuntu 22.04<br>Linux Mint 21 | `jammy` |
| Ubuntu 24.04<br>Linux Mint 22 | `noble` |
| Ubuntu 26.04 | `resolute` |
| Debian 12<br>Devuan 5 (Daedalus) | `bookworm` |
| Debian 13<br>Devuan 6 (Excalibur)<br>LMDE 7 | `trixie` |

Arquitetura: `amd64`; o GTK2-ng e o GTK2-king também têm pacotes `i386` para
sistemas com multilib em todos os alvos.

## Como usar

### Jeito fácil: um pacote só

Baixe o [kiyoshi-packages-repo_all.deb](https://kiyoshispreclerg.github.io/kiyoshi-packages/kiyoshi-packages-repo_all.deb)
e instale (duplo clique, ou `sudo apt install ./kiyoshi-packages-repo_all.deb`).
Ele instala a chave e grava a fonte do apt do seu sistema (Ubuntu 22.04/24.04/26.04,
Linux Mint 21/22, Debian 12/13, Devuan 5/6, LMDE 7); depois, `sudo apt update`. Ele pergunta qual canal do
XLibre ativar (`beta`, o padrão, ou `stable`); para mudar depois:
`sudo dpkg-reconfigure kiyoshi-packages-repo`. Remover o pacote remove a fonte e a chave.

### Manualmente

```sh
sudo install -d -m 0755 /etc/apt/keyrings
sudo curl -fsSL -o /etc/apt/keyrings/kiyoshi-packages.gpg \
    https://kiyoshispreclerg.github.io/kiyoshi-packages/kiyoshi-packages.gpg

# SUITE: jammy, noble, resolute, bookworm ou trixie
# COMPONENTES: "main" só para os programas; mais "stable" ou "beta" (um dos dois) para o XLibre
echo "deb [signed-by=/etc/apt/keyrings/kiyoshi-packages.gpg] https://kiyoshispreclerg.github.io/kiyoshi-packages SUITE main beta" |
    sudo tee /etc/apt/sources.list.d/kiyoshi-packages.list

sudo apt update
```

## XLibre

O servidor X XLibre, compilado para os quatro sistemas a partir das tags de
release oficiais do [X11Libre](https://github.com/X11Libre), com o empacotamento
`debian/` do [NexusSfan](https://github.com/xlibre-debian) e os mesmos nomes de
pacote dele (`xserver-xlibre-core`,
`xserver-xlibre-input-libinput`, `xserver-xlibre-video-amdgpu`, `xlibre`, ...),
mais um `x11proto-dev` mais novo.

| Componente | Conteúdo |
|---|---|
| `stable` | XLibre 25.1.x e seus drivers |
| `beta` | XLibre 25.3.x e seus drivers |
| `main` | o que os dois dividem (`x11proto-dev`) e os programas abaixo |

Ative **um só** entre `stable` e `beta`, não os dois. A instalação padrão pelo
pacote do repositório ativa a `beta` (XLibre 25.3); ele pergunta via debconf, então
você pode escolher a `stable`, e trocar quando quiser com
`sudo dpkg-reconfigure kiyoshi-packages-repo`.

### xserver-xis-core

O `xserver-xis-core` é o servidor XiS (o fork do XLibre do Kiyoshi) como substituto
direto do `xserver-xlibre-core`, tanto na `stable` (baseada no XLibre 25.1)
quanto na `beta` (25.3). Ele fornece,
conflita e substitui esse pacote: você instala o que preferir e o resto
(drivers, `xserver-xlibre`) continua funcionando com qualquer um:

```sh
sudo apt install xserver-xlibre-core    # XLibre
sudo apt install xserver-xis-core        # XiS: substitui o xserver-xlibre-core
```

## GTK2-ng

O [gtk2-ng](https://git.devuan.org/Daemonratte/gtk2-ng) é o projeto de revival do
GTK2 (o GTK 2.24.33 mantido vivo), construído aqui para todos os sistemas da
tabela como substituto direto do GTK2 da distribuição: mesma biblioteca, mesma
ABI, o empacotamento da própria distribuição com os patches que ainda aplicam. O
metapacote `gtk2-ng` troca os pacotes de GTK2 da distribuição pelos nossos. Os
programas que precisam do `libgtk2.0-0` continuam funcionando, porque os nossos
pacotes fornecem esses nomes.

Uma alternativa é o **GTK2-king**, o fork do gtk2-ng do Kiyoshi com suporte a
`X-DENSITY` (`sudo apt install gtk2-king`), como o XiS é para o XLibre. Os dois
pacotes estão no componente `main`.

```sh
sudo apt install gtk2-ng
# para voltar ao GTK2 da distribuição (libgtk2.0-0t64 no Ubuntu 24.04/26.04 e no Debian 13):
sudo apt install libgtk2.0-0 libgtk2.0-common libgtk2.0-bin
```

Instale e troque com o `apt` na linha de comando, como acima, não pelo
Synaptic: o resolvedor dele não acompanha o Provides/Conflicts versionado
que esses pacotes usam para substituir o GTK2 da distribuição e, em vez de
manter os programas que dependem da biblioteca antiga, propõe removê-los.
O apt resolve a mesma transação corretamente, removendo só os pacotes da
distribuição que estão sendo substituídos.

Num sistema multilib (GTK2 i386 instalado), nomeie as duas arquiteturas
no mesmo comando ao instalar. O metapacote só recomenda os pacotes
i386, e onde o arquivo i386 da distribuição está atrasado (Ubuntu
26.04) o apt pula essa recomendação em silêncio e só o lado amd64
troca, deixando a biblioteca i386 da distribuição no lugar. Nomear
todos os pacotes runtime das duas arquiteturas força o apt a resolver
a transação inteira de uma vez:

```sh
sudo apt install gtk2-ng libgtk2-ng-0:amd64 libgtk2-ng-0:i386 libgail-ng-18:amd64 libgail-ng-18:i386 libgail-ng-common:amd64 libgail-ng-common:i386 gtk2-ng-engines-pixbuf:amd64 gtk2-ng-engines-pixbuf:i386
# o mesmo vale para o gtk2-king, com king no lugar de ng em todos os nomes
```

Trocar de flavor num sistema multilib também precisa nomear as duas
arquiteturas no mesmo comando. Instalar só o lado amd64 deixa o
gtk2-ng/gtk2-king da outra arquitetura no lugar, e o dpkg então recusa a biblioteca nova porque a
antiga fornece e conflita o nome do pacote da distribuição entre
arquiteturas:

```sh
sudo apt install gtk2-king libgtk2-king-0:i386 libgail-king-18:i386
# o mesmo vale para o gtk2-ng; e para voltar, nomeie as duas arquiteturas:
sudo apt install libgtk2.0-0 libgtk2.0-0:i386 libgail18 libgail18:i386
```

As versões são do tipo `2.24.33+git20260903-1ng1~ubuntu24.04`: a data é a do
commit do gtk2-ng de que foram construídos.

## Programas

| Pacote | |
|---|---|
| `kikarinhas` | [kikarinhas](https://github.com/kiyoshispreclerg/kikarinhas) |
| `kisnitch` | [kisnitch](https://github.com/kiyoshispreclerg/kisnitch) |
| `kiplay` | [kiplay](https://github.com/kiyoshispreclerg/kiplay) |
| `kisword` | [kisword](https://github.com/kiyoshispreclerg/kisword) |
| `kiremote`, `kiremote-gtk`, `kiremote-kidesktop` | [kiremote](https://github.com/kiyoshispreclerg/kiremote) |
| `kidisks` | [kidisks](https://github.com/kiyoshispreclerg/kidisks) |
| `kidesktop-core`, `kidesktop-base` | [kidesktop](https://github.com/kiyoshispreclerg/kidesktop) |
| `obs-studio` | [fork do Kiyoshi](https://github.com/kiyoshispreclerg/obs-studio) |

As versões dos pacotes levam o alvo (por exemplo `0.4.0~ubuntu22.04`), então
cada sistema recebe um pacote compilado nele.

## Como funciona

Os projetos compilam seus próprios `.deb` a cada release; o XLibre e o XiS são
compilados neste repositório. Todo `.deb` fica guardado como asset do Release
`pool`, e o workflow `Publish` reconstrói o repositório inteiro a partir dele
com `reprepro`, assina e publica no GitHub Pages.

- `xlibre/`: scripts de build do XLibre (stable, beta) e do `xserver-xis-core`
- `packages.yml`: projetos cujos releases são importados
- `scripts/`, `repo/`: ingest e publish
- `.github/workflows/`: CI

Notas de desenho: [PLANO.md](PLANO.md).
