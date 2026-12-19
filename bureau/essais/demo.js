// Faux moteur pour la démonstration. ?systeme=windows imite Windows.
{
  const ecoutes = {}, emettre = (nom, payload) => ecoutes[nom]?.forEach(f => f({ payload }));
  const sha = '0'.repeat(64), systeme = (family, name, detail, taille, plus) => ({ family, name, detail, url: `https://exemple.fr/${encodeURIComponent(name)}.iso`,
    download_size: taille, extracted_size: null, checksum: { kind: 'download', value: sha }, icon: null, downloaded: false, ...plus });
  const systems = [
    systeme('pc', 'Ubuntu 26.04', 'Version longue durée, conseillée', 6.48e9), systeme('pc', 'Linux Mint 27 Cinnamon', 'Bureau Cinnamon, le plus courant', 3.32e9, { downloaded: true }),
    systeme('pc', 'Debian 13.8.0 GNOME', 'Bureau GNOME, utilisable sans installer', 3.82e9), systeme('pc', 'Fedora 45 KDE', 'Bureau KDE Plasma', 3.1e9), systeme('pc', 'Bodhi 7.0', 'Léger, bureau Moksha', null, { checksum: { kind: 'none' } }),
    ...Array.from({ length: 300 }, (_, i) => systeme('boards', `Orange Pi ${i + 1}`, 'Armbian, Debian 13, sans bureau', 4e8, { url: `https://dl.armbian.com/orangepi${i + 1}/archive/Armbian_26.11.3_Orangepi${i + 1}_trixie_current_6.18.65_minimal.img.xz` })),
    systeme('raspberry', 'Raspberry Pi OS (64-bit)', 'Debian avec le bureau Raspberry Pi', 1.2e9, { extracted_size: 6e9, devices: ['pi3-64bit', 'pi4-64bit', 'pi5-64bit'] }), systeme('raspberry', 'Raspberry Pi OS (32-bit)', 'Debian avec le bureau Raspberry Pi', 1.1e9, { extracted_size: 5e9, devices: ['pi1-32bit', 'pi2-32bit', 'pi3-32bit', 'pi4-32bit'] }), systeme('raspberry', 'Image sans modèle annoncé', 'Essai', 5e8, { devices: [] }), systeme('network', 'OPNsense 26.7', 'Pare-feu, installation avec écran et clavier', 5.1e8), systeme('tools', 'GParted Live 1.8', 'Partitionnement de disques', 6e8),
  ];
  const windows = location.search.includes('windows');
  let choix = null, arret = false;
  const disque = (i, name, size, bus, volumes) => ({ id: windows ? `\\\\.\\PhysicalDrive${i}` : `/dev/sd${'abc'[i]}`, name, size, bus, volumes, writable: true, is_virtual: false, serial: '' });
  const disques = () => [disque(1, 'SanDisk Ultra', 3.1e10, 'USB', ['CLE']), disque(2, 'Carte SD', 2e9, 'SD', []), disque(0, 'Samsung T7', 1e12, 'USB', ['Sauvegardes'])].map(d => {
    const taille = choix?.system ? choix.system.extracted_size ?? choix.system.download_size ?? 0 : choix?.file?.minimum_size ?? 0;
    return { ...d, obstacle: taille > d.size ? 'Trop petit pour ce système' : null };
  });
  const attendre = ms => new Promise(r => setTimeout(r, ms));
  async function travail() {
    for (const phase of [...(choix.system ? ['downloading', 'checking'] : []), 'preparing', 'writing', 'finishing', 'verifying']) {
      const chiffre = ['downloading', 'writing', 'verifying'].includes(phase);
      for (let i = 0; i <= 20; i++) {
        if (arret) return emettre('travail', { error: 'Flash annulé.' });
        emettre('travail', { progress: { phase, fraction: chiffre ? i / 20 : null, bytes: 6.48e9 * i / 20, speed: 9.2e7 } });
        await attendre(chiffre ? 150 : 50);
      }
    }
    emettre('travail', choix.system?.name.startsWith('Debian') ? { error: "La vérification a échoué : le contenu relu ne correspond pas à l'image. La carte ou la clé est probablement défectueuse, ou sa capacité est fausse." }
      : { done: { bytes: 6.48e9, sha256: sha, seconds: 214, ejected: true, bootable: true } });
  }
  const commandes = {
    context: async () => ({ platform: windows ? 'windows' : 'linux', splitter: windows, sheets: await (await fetch('fiches.json')).json() }),
    catalogue: () => ({ systems, checked: Date.now() / 1000, unavailable: [], refreshing: false, stored: 3.32e9 }),
    refresh: async () => { await attendre(800); emettre('catalogue', commandes.catalogue()); },
    disks: disques, choose: ({ choice }) => { choix = choice; }, measure: () => 8e8, pick: () => '/home/moi/Win11_25H2_French_x64.iso',
    inspect: async ({ path }) => { await attendre(500); return { path, name: path.split('/').pop(), kind: 'raw', file_size: 7e9, exact_size: 7e9, minimum_size: 7e9, zip_entry: null, has_partition_table: false, is_windows: path.includes('Win') }; },
    resolve: async ({ text }) => { await attendre(500); if (!text.includes('/')) throw "Cette adresse n'est pas valide."; return [systeme('link', 'haos_rpi5-64-18.5.img.xz', 'operating-system 18.5', 4e8, { url: 'https://github.com/a/b/c.img.xz' })]; },
    remove_images: () => {}, open_page: () => {}, cancel: () => { arret = true; }, start: () => { arret = false; travail(); },
  };
  window.__TAURI__ = { core: { invoke: async (nom, a) => structuredClone(await commandes[nom](a ?? {})) }, event: { listen: async (nom, f) => { (ecoutes[nom] ??= []).push(f); } } };
}
