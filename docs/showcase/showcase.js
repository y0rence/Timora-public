'use strict';

const fileIndex = document.querySelector('[data-file-index]');
if (fileIndex) {
  const search = fileIndex.querySelector('[data-file-search]');
  const input = search.querySelector('input');
  const status = search.querySelector('[data-file-status]');
  const normalize = value => value.toLocaleLowerCase('ru').replaceAll('ё', 'е');
  const groups = Array.from(fileIndex.querySelectorAll('[data-file-group]'), group => {
    const category = group.querySelector('h3').textContent;
    const entries = Array.from(group.querySelectorAll('li'), entry => {
      const link = entry.querySelector('a');
      const path = new URL(link.href).pathname.split('/blob/main/').pop();
      return { entry, text: normalize(`${category} ${link.textContent} ${path}`) };
    });
    return { group, entries };
  });
  const total = groups.reduce((count, { entries }) => count + entries.length, 0);

  function filterFiles() {
    const terms = normalize(input.value).trim().split(/\s+/).filter(Boolean);
    let matches = 0;
    for (const { group, entries } of groups) {
      let groupMatches = 0;
      for (const { entry, text } of entries) {
        entry.hidden = !terms.every(term => text.includes(term));
        if (!entry.hidden) groupMatches++;
      }
      group.hidden = groupMatches === 0;
      matches += groupMatches;
    }
    status.textContent = matches ? `Показано ${matches} из ${total}` : 'Файлы не найдены. Попробуйте другое название или часть пути.';
  }

  input.addEventListener('input', filterFiles);
  filterFiles();
  search.hidden = false;
}

const themeSelect = document.querySelector('[data-theme-select]');
if (themeSelect) {
  const themeKey = 'timora-readme-theme';

  function applyTheme() {
    const theme = themeSelect.value;
    if (theme === 'light' || theme === 'dark') document.documentElement.dataset.theme = theme;
    else delete document.documentElement.dataset.theme;
  }

  try {
    const savedTheme = localStorage.getItem(themeKey);
    if (savedTheme === 'light' || savedTheme === 'dark') themeSelect.value = savedTheme;
  } catch {
    // В браузере без хранилища тема действует до закрытия страницы.
  }
  applyTheme();
  themeSelect.hidden = false;
  themeSelect.addEventListener('change', () => {
    applyTheme();
    try { localStorage.setItem(themeKey, themeSelect.value); } catch { /* Выбор уже применён. */ }
  });
}

const gallery = document.querySelector('[data-gallery]');
if (gallery) {
  const controls = gallery.querySelector('[data-gallery-controls]');
  const devices = [...controls.querySelectorAll('[data-device]')];
  const panels = [...gallery.querySelectorAll('[data-panel]')];
  const arrows = [...controls.querySelectorAll('[data-direction]')];
  const prefersReducedMotion = matchMedia('(prefers-reduced-motion: reduce)');
  let rail = null;

  function updateArrows() {
    const max = rail.scrollWidth - rail.clientWidth;
    arrows[0].disabled = rail.scrollLeft <= 1;
    arrows[1].disabled = rail.scrollLeft >= max - 1;
  }

  function showDevice(device) {
    for (const panel of panels) panel.hidden = panel.dataset.panel !== device;
    for (const button of devices) button.setAttribute('aria-pressed', String(button.dataset.device === device));
    rail = panels.find(panel => !panel.hidden).querySelector('.gallery-rail');
    updateArrows();
  }

  function move(direction) {
    const cards = rail.children;
    if (cards.length < 2) return;
    const distance = cards[1].offsetLeft - cards[0].offsetLeft;
    rail.scrollBy({ left: distance * direction, behavior: prefersReducedMotion.matches ? 'auto' : 'smooth' });
  }

  for (const button of devices) button.addEventListener('click', () => showDevice(button.dataset.device));
  for (const button of arrows) button.addEventListener('click', () => move(Number(button.dataset.direction)));
  for (const panel of panels) {
    panel.querySelector('.gallery-fallback-heading').hidden = true;
    const panelRail = panel.querySelector('.gallery-rail');
    panelRail.addEventListener('scroll', () => {
      if (panelRail === rail) updateArrows();
    }, { passive: true });
    panelRail.addEventListener('keydown', event => {
      if (event.target !== panelRail || !['ArrowLeft', 'ArrowRight'].includes(event.key)) return;
      event.preventDefault();
      move(event.key === 'ArrowLeft' ? -1 : 1);
    });
  }
  window.addEventListener('resize', updateArrows);
  controls.hidden = false;
  showDevice(devices[0].dataset.device);
}

const releaseControls = document.querySelector('[data-release-controls]');
if (releaseControls) {
  const releases = document.querySelectorAll('[data-release]');
  const choices = releaseControls.querySelectorAll('[data-channel]');
  for (const choice of choices) {
    choice.addEventListener('click', () => {
      for (const button of choices) button.setAttribute('aria-pressed', String(button === choice));
      for (const release of releases) release.hidden = choice.dataset.channel !== 'all' && release.dataset.release !== choice.dataset.channel;
    });
  }
  releaseControls.hidden = false;
}

const architecture = document.querySelector('[data-architecture]');
if (architecture) {
  const controls = architecture.querySelector('[data-flow-controls]');
  const choices = controls.querySelectorAll('[data-flow]');
  const panels = architecture.querySelectorAll('[data-flow-panel]');

  function showFlow(flow) {
    for (const choice of choices) choice.setAttribute('aria-pressed', String(choice.dataset.flow === flow));
    for (const panel of panels) panel.hidden = panel.dataset.flowPanel !== flow;
  }

  for (const choice of choices) choice.addEventListener('click', () => showFlow(choice.dataset.flow));
  showFlow(choices[0].dataset.flow);
  controls.hidden = false;
}

const preview = document.querySelector('[data-preview-dialog]');
if (preview && typeof preview.showModal === 'function') {
  const image = preview.querySelector('[data-preview-image]');
  const title = preview.querySelector('[data-preview-title]');
  for (const link of document.querySelectorAll('[data-preview]')) {
    link.addEventListener('click', event => {
      if (event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return;
      const description = link.querySelector('img').alt;
      image.src = link.href;
      image.alt = description;
      title.textContent = description;
      event.preventDefault();
      preview.showModal();
    });
  }
  preview.addEventListener('close', () => image.removeAttribute('src'));
}

for (const button of document.querySelectorAll('[data-copy]')) {
  const code = document.getElementById(button.dataset.copy);
  const status = button.closest('.code-panel').querySelector('[data-copy-status]');
  button.hidden = false;
  button.addEventListener('click', async () => {
    try {
      await navigator.clipboard.writeText(code.textContent);
      status.textContent = 'Команды скопированы.';
    } catch {
      const range = document.createRange();
      range.selectNodeContents(code);
      const selection = window.getSelection();
      selection.removeAllRanges();
      selection.addRange(range);
      status.textContent = 'Команды выделены. Скопируйте их вручную.';
    }
  });
}
