import { supabase } from './supabase.js';
import { state, loadMe, loadPeople, isDirector } from './state.js';
import { esc, avatar, ROLES, errorMessage } from './ui.js';
import { loadDepartments } from './departments.js';
import { startRealtime, stopRealtime } from './realtime.js';
import { loadTimer, mountTimerBar, clearTimer } from './timer.js';
import { mountBell, clearBell } from './notifications.js';
import { loadFavourites, mountFavouritesMenu } from './favourites.js';
import { renderLogin } from './pages/login.js';
import { renderMyTasks } from './pages/my-tasks.js';
import { renderMyTime } from './pages/my-time.js';
import { renderCampaigns } from './pages/campaigns.js';
import { renderCampaign } from './pages/campaign.js';
import { renderCapacityPage } from './pages/settings.js';
import { renderDesignSystem } from './pages/design-system.js';
import { renderProfile } from './pages/profile.js';
import { renderDashboards } from './pages/dashboards.js';
import { renderHelp } from './pages/help.js';
import { renderSearch, searchHref } from './pages/search.js';
import { renderForms, renderForm } from './pages/forms.js';
import { renderPortfolios, renderPortfolio } from './pages/portfolios.js';
import { mountSearchSuggestions } from './search-suggest.js';
import { closeTaskPanel } from './pages/task-panel.js';

const ALL = ['admin', 'member', 'director'];
const WORK = ['admin', 'member'];
// Dashboards: Admins and directors only, not team members (Carlota, 26 Nov)
const LEADS = ['admin', 'director'];

// Each page, who can open it, and the nav item it belongs to
const ROUTES = [
  { path: /^\/todos$/, roles: WORK, redirect: '/my-tasks' },
  { path: /^\/my-tasks$/, roles: WORK, nav: 'my-tasks', render: renderMyTasks },
  { path: /^\/campaigns$/, roles: WORK, nav: 'campaigns', wide: true, render: renderCampaigns },
  // wide: the page uses the whole screen (a project's List, Board and Calendar need it)
  { path: /^\/campaigns\/([0-9a-f-]{36})$/, roles: WORK, nav: 'campaigns', wide: true, render: (el, id) => renderCampaign(el, id) },
  // A shared task link: the campaign with that task open
  { path: /^\/campaigns\/([0-9a-f-]{36})\/tasks\/([0-9a-f-]{36})$/, roles: WORK, nav: 'campaigns', wide: true, render: (el, id, task) => renderCampaign(el, id, task) },
  { path: /^\/my-time$/, roles: WORK, nav: 'my-time', render: renderMyTime },
  { path: /^\/portfolios$/, roles: ALL, nav: 'portfolios', render: renderPortfolios },
  { path: /^\/portfolios\/([0-9a-f-]{36})$/, roles: ALL, nav: 'portfolios', render: (el, id) => renderPortfolio(el, id) },
  { path: /^\/forms$/, roles: ALL, nav: 'forms', render: renderForms },
  { path: /^\/forms\/([0-9a-f-]{36})$/, roles: ALL, nav: 'forms', render: (el, id) => renderForm(el, id) },
  { path: /^\/dashboards$/, roles: LEADS, nav: 'dashboards', render: el => renderDashboards(el) },
  { path: /^\/dashboards\/present$/, roles: LEADS, nav: 'dashboards', render: el => renderDashboards(el, { present: true }) },
  { path: /^\/capacity\/(people|departments|rules|budgets|calendar)$/, roles: ['admin'], nav: 'capacity', render: (el, section) => renderCapacityPage(el, section) },
  { path: /^\/capacity$/, roles: ['admin'], redirect: '/capacity/people' },
  { path: /^\/design-system$/, roles: ['admin'], nav: null, render: renderDesignSystem },
  // Old addresses
  { path: /^\/(people|settings|settings\/people)$/, roles: ['admin'], redirect: '/capacity/people' },
  { path: /^\/settings\/capacity$/, roles: ['admin'], redirect: '/capacity/rules' },
  { path: /^\/settings\/design-system$/, roles: ['admin'], redirect: '/design-system' },
  { path: /^\/profile$/, roles: ALL, nav: null, render: renderProfile },
  { path: /^\/help$/, roles: ALL, nav: null, render: renderHelp },
  { path: /^\/search(\?.*)?$/, roles: WORK, nav: null, render: el => renderSearch(el) },
];

// The beta feedback form (35_atlas_feedback.sql): the Feedback link opens it
const FEEDBACK_FORM = '294f0984-7581-53ec-b9a0-8c40d52e55c9';

const NAV = [
  { key: 'my-tasks', label: 'My tasks', href: '#/my-tasks', roles: WORK },
  { key: 'campaigns', label: 'Projects', href: '#/campaigns', roles: WORK },
  { key: 'my-time', label: 'My time', href: '#/my-time', roles: WORK },
  { key: 'portfolios', label: 'Portfolios', href: '#/portfolios', roles: ALL },
  { key: 'forms', label: 'Forms', href: '#/forms', roles: ALL },
  { key: 'dashboards', label: 'Dashboards', href: '#/dashboards', roles: LEADS },
  { key: 'capacity', label: 'Capacity', href: '#/capacity/people', roles: ['admin'] },
];

// Directors land on Dashboards; everyone else on My tasks, with their
// to-dos at the top (also where the DSD Atlas logo goes)
function homePath() {
  return isDirector() ? '/dashboards' : '/my-tasks';
}

const app = document.getElementById('app');
let currentUserId = null;

// ---------------------------------------------------------------------------
// Sign-in state
// ---------------------------------------------------------------------------

// A failed or expired sign-in link comes back as #error=...&error_description=...
function readLinkError() {
  const hash = window.location.hash;
  if (!hash.includes('error_description=')) return null;
  const params = new URLSearchParams(hash.slice(1));
  history.replaceState(null, '', window.location.pathname);
  const code = params.get('error_code');
  if (code === 'otp_expired') return 'That sign-in link has expired or was already used. Ask for a new one below.';
  return params.get('error_description') || 'That sign-in link did not work. Ask for a new one below.';
}

const linkError = readLinkError();

supabase.auth.onAuthStateChange((event, session) => {
  // Run outside the callback so Supabase calls inside don't wait on each other
  setTimeout(() => handleAuth(session), 0);
});

async function handleAuth(session) {
  const userId = session?.user?.id || null;
  if (userId === currentUserId && (userId || app.querySelector('.login'))) return;
  currentUserId = userId;

  if (!userId) {
    state.me = null;
    state.people = [];
    state.departments = [];
    stopRealtime();
    clearTimer();
    clearBell();
    renderLogin(app, { error: linkError });
    return;
  }

  try {
    const me = await loadMe(userId);
    if (!me) {
      currentUserId = null;
      await supabase.auth.signOut();
      renderLogin(app, { error: 'Your account is not active. Ask Carlota if you need access.' });
      return;
    }
    await Promise.all([loadPeople(), loadDepartments(), loadFavourites().catch(() => {})]);
  } catch (error) {
    app.innerHTML = `<div class="splash">Could not load the app: ${esc(errorMessage(error))}</div>`;
    return;
  }

  renderShell();
  startRealtime();
  mountBell(app.querySelector('.bell-slot'));
  if (!isDirector()) {
    mountTimerBar(app.querySelector('.timer-slot'));
    mountFavouritesMenu(app.querySelector('.fav-slot'));
    loadTimer().catch(() => {});
  }
  if (!window.location.hash.startsWith('#/')) {
    history.replaceState(null, '', `${window.location.pathname}#${homePath()}`);
  }
  route();
}

// ---------------------------------------------------------------------------
// Shell: top bar, navigation and the page area
// ---------------------------------------------------------------------------

function renderShell() {
  const role = state.me.role;
  app.innerHTML = `
    <header class="topbar">
      <a class="brand" href="#${homePath()}">
        <span class="brand-mark" aria-hidden="true">A</span>
        <span class="brand-name">DSD Atlas</span>
      </a>
      <nav class="nav" aria-label="Main">
        ${NAV.filter(item => item.roles.includes(role)).map(item =>
          `<a class="nav-link" data-nav="${item.key}" href="${item.href}">${esc(item.label)}</a>`).join('')}
      </nav>
      ${role !== 'director' ? `
        <form class="topbar-search" role="search" data-topbar-search>
          <input type="search" name="q" placeholder="Search" aria-label="Search everything" autocomplete="off" maxlength="200" title="Search everything (press / )">
        </form>
        <a class="icon-btn topbar-search-link" href="#/search" aria-label="Search everything" title="Search">${SEARCH_ICON}</a>` : ''}
      ${role !== 'director' ? '<div class="fav-slot"></div>' : ''}
      <a class="btn btn-ghost btn-small topbar-feedback" href="#/forms/${FEEDBACK_FORM}" title="Tell us about a bug, an idea, a question or anything confusing in Atlas">Feedback</a>
      <div class="timer-slot"></div>
      <div class="bell-slot"></div>
      <div class="user-menu">
        <button class="user-button" type="button" aria-haspopup="true" aria-expanded="false" title="${esc(state.me.name)}">
          ${avatar(state.me, 32)}
        </button>
        <div class="menu" hidden>
          <div class="menu-head">
            <strong>${esc(state.me.name)}</strong>
            <span>${esc(ROLES[role])}</span>
          </div>
          <div class="menu-appearance">
            <span>Appearance</span>
            <div class="view-switch" role="group" aria-label="Appearance">
              <button type="button" data-theme-choice="light">Light</button>
              <button type="button" data-theme-choice="dark">Dark</button>
              <button type="button" data-theme-choice="auto" title="Follow my computer's setting">Auto</button>
            </div>
          </div>
          <a class="menu-item" href="#/profile">Profile</a>
          <a class="menu-item" href="#/help">Help</a>
          <a class="menu-item" href="#/forms/${FEEDBACK_FORM}">Give feedback</a>
          ${role === 'admin' ? '<a class="menu-item" href="#/design-system">Design system</a>' : ''}
          <button class="menu-item" type="button" data-sign-out>Sign out</button>
        </div>
      </div>
    </header>
    <main class="page" id="page"></main>`;

  const button = app.querySelector('.user-button');
  const menu = app.querySelector('.user-menu .menu');
  const setOpen = open => { menu.hidden = !open; button.setAttribute('aria-expanded', String(open)); };
  button.addEventListener('click', event => { event.stopPropagation(); setOpen(menu.hidden); });
  document.addEventListener('click', event => {
    if (!menu.contains(event.target)) setOpen(false);
  });
  menu.querySelector('[data-sign-out]').addEventListener('click', () => supabase.auth.signOut());

  // Search: Enter opens the Search page with the words
  const search = app.querySelector('[data-topbar-search]');
  if (search) mountSearchSuggestions(search);
  search?.addEventListener('submit', event => {
    event.preventDefault();
    const q = search.elements.q.value.trim();
    if (!q) return;
    search.elements.q.value = '';
    search.elements.q.blur();
    window.location.hash = searchHref(q);
  });

  // Light, Dark, or Auto (follow the computer); remembered on this browser
  const showTheme = () => {
    const current = document.documentElement.dataset.theme || 'auto';
    menu.querySelectorAll('[data-theme-choice]').forEach(b =>
      b.setAttribute('aria-pressed', String(b.dataset.themeChoice === current)));
  };
  menu.querySelectorAll('[data-theme-choice]').forEach(button => button.addEventListener('click', () => {
    const choice = button.dataset.themeChoice;
    if (choice === 'auto') delete document.documentElement.dataset.theme;
    else document.documentElement.dataset.theme = choice;
    try {
      if (choice === 'auto') localStorage.removeItem('mpm-theme');
      else localStorage.setItem('mpm-theme', choice);
    } catch { /* not saved; fine */ }
    showTheme();
  }));
  showTheme();
}

const SEARCH_ICON = '<svg viewBox="0 0 16 16" width="18" height="18" aria-hidden="true"><circle cx="7" cy="7" r="4.5" fill="none" stroke="currentColor" stroke-width="1.6"/><path d="m10.5 10.5 3.5 3.5" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/></svg>';

// Press / anywhere (outside a text box) to jump to search
document.addEventListener('keydown', event => {
  if (event.key !== '/' || event.metaKey || event.ctrlKey || event.altKey) return;
  if (event.target.closest('input, textarea, select, [contenteditable="true"]') || document.querySelector('dialog[open]')) return;
  const box = window.location.hash.startsWith('#/search')
    ? document.querySelector('.search-page-form input')
    : document.querySelector('[data-topbar-search] input');
  if (!box || !box.offsetParent) return;
  event.preventDefault();
  box.focus();
});

// The Profile page fires this after a name or photo change
window.addEventListener('me-updated', () => {
  const button = app.querySelector('.user-button');
  if (!button || !state.me) return;
  button.innerHTML = avatar(state.me, 32);
  button.title = state.me.name;
  app.querySelector('.user-menu .menu-head strong').textContent = state.me.name;
});

function route() {
  if (!state.me) return;
  const path = window.location.hash.replace(/^#/, '');
  const match = ROUTES.map(r => ({ r, m: path.match(r.path) })).find(x => x.m);

  if (!match || !match.r.roles.includes(state.me.role)) {
    window.location.hash = homePath();
    return;
  }
  if (match.r.redirect) {
    window.location.hash = match.r.redirect;
    return;
  }
  // Present view hides the top bar; any other page shows it again
  document.body.classList.remove('presenting');

  app.querySelectorAll('.nav-link').forEach(link =>
    link.classList.toggle('active', link.dataset.nav === match.r.nav));
  app.querySelector('.user-menu .menu')?.setAttribute('hidden', '');

  // The task panel sits beside the page on wide screens, so close it when
  // going to another page (keeping the address just typed or clicked)
  closeTaskPanel({ keepAddress: true });

  // A fresh element per visit, so a page's live-update listeners stop once it's left
  const view = document.createElement('div');
  const main = document.getElementById('page');
  main.classList.toggle('page-wide', Boolean(match.r.wide));
  main.replaceChildren(view);
  window.scrollTo(0, 0);
  match.r.render(view, ...match.m.slice(1));
}

window.addEventListener('hashchange', route);
