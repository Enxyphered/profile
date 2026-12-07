(() => {
  // 1. Sticky spine active-section tracking
  const links = document.querySelectorAll('.spine__nav a');
  const sections = document.querySelectorAll('main section[id]');
  if (links.length > 0 && sections.length > 0 && 'IntersectionObserver' in window) {
    const observer = new IntersectionObserver(
      (entries) => {
        entries.forEach((entry) => {
          if (entry.isIntersecting) {
            links.forEach((a) =>
              a.classList.toggle('is-active', a.getAttribute('href') === '#' + entry.target.id)
            );
          }
        });
      },
      {
        rootMargin: window.matchMedia('(orientation: portrait)').matches
          ? '-75% 0px -15% 0px'
          : '-40% 0px -45% 0px',
      }
    );
    sections.forEach((sec) => observer.observe(sec));
  }

  // 2. Contact & OTP partial HTML swaps + 6-slot keyboard UX
  const contactSection = document.getElementById('sec-contact');
  if (!contactSection) return;

  // Fallback for browsers without CSS `field-sizing: content` (e.g. Safari/iOS, Firefox)
  const supportsFieldSizing =
    typeof CSS !== 'undefined' &&
    typeof CSS.supports === 'function' &&
    CSS.supports('field-sizing', 'content');

  let inputMirror = null;

  function sizeInlineInput(input) {
    if (supportsFieldSizing || !input) return;
    if (!inputMirror) {
      inputMirror = document.createElement('span');
      inputMirror.setAttribute('aria-hidden', 'true');
      inputMirror.style.cssText =
        'position:fixed;top:-9999px;left:-9999px;visibility:hidden;white-space:pre;pointer-events:none;box-sizing:border-box;';
      document.body.appendChild(inputMirror);
    }
    const cs = getComputedStyle(input);
    inputMirror.style.fontFamily = cs.fontFamily;
    inputMirror.style.fontSize = cs.fontSize;
    inputMirror.style.fontStyle = cs.fontStyle;
    inputMirror.style.fontWeight = cs.fontWeight;
    inputMirror.style.letterSpacing = cs.letterSpacing;
    inputMirror.style.paddingLeft = cs.paddingLeft;
    inputMirror.style.paddingRight = cs.paddingRight;
    inputMirror.textContent = input.value || input.placeholder || '';
    const width = Math.ceil(inputMirror.getBoundingClientRect().width) + 2;
    input.style.width = width + 'px';
  }

  function syncInlineInputs(container) {
    if (supportsFieldSizing) return;
    container.querySelectorAll('.contact-form__input').forEach(sizeInlineInput);
  }

  if (!supportsFieldSizing) {
    syncInlineInputs(contactSection);
    if (document.fonts && document.fonts.ready) {
      document.fonts.ready.then(() => syncInlineInputs(contactSection));
    }
    window.addEventListener('resize', () => syncInlineInputs(contactSection));
  }

  function syncOtpCode(container) {
    const slots = container.querySelectorAll('.otp__slot');
    const hidden = container.querySelector('input[name="code"]');
    if (!slots.length || !hidden) return;
    hidden.value = Array.from(slots)
      .map((el) => (el.value || '').replace(/\D/g, '').slice(0, 1))
      .join('');
  }

  function focusFirstEmptySlot(container) {
    const slots = Array.from(container.querySelectorAll('.otp__slot'));
    if (!slots.length) return;
    const empty = slots.find((el) => !el.value);
    (empty || slots[slots.length - 1]).focus();
  }

  async function postPartial(url, params) {
    contactSection.setAttribute('aria-busy', 'true');
    const buttons = contactSection.querySelectorAll('button');
    buttons.forEach((btn) => {
      btn.disabled = true;
    });

    try {
      const res = await fetch(url, {
        method: 'POST',
        headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
        body: new URLSearchParams(params).toString(),
      });
      const html = await res.text();
      if (html) {
        contactSection.innerHTML = html;
        syncInlineInputs(contactSection);
        focusFirstEmptySlot(contactSection);
      } else {
        buttons.forEach((btn) => {
          btn.disabled = false;
        });
      }
    } catch (err) {
      console.error('[contact] request failed', err);
      buttons.forEach((btn) => {
        btn.disabled = false;
      });
    } finally {
      contactSection.removeAttribute('aria-busy');
    }
  }

  contactSection.addEventListener('submit', (e) => {
    const form = e.target.closest('form[data-contact-form]');
    if (!form) return;
    e.preventDefault();
    syncOtpCode(form);
    const data = new FormData(form);
    postPartial(form.action, data);
  });

  contactSection.addEventListener('click', (e) => {
    const btn = e.target.closest('button[data-contact-action]');
    if (!btn) return;
    e.preventDefault();
    const url = btn.getAttribute('data-url');
    if (!url) return;
    const params = {};
    const contactVal = btn.getAttribute('data-contact');
    if (contactVal !== null) {
      params.contact = contactVal;
    }
    const token = btn.getAttribute('data-token');
    if (token !== null) {
      params.token = token;
    }
    postPartial(url, params);
  });

  contactSection.addEventListener('input', (e) => {
    const inlineInput = e.target.closest('.contact-form__input');
    if (inlineInput) {
      sizeInlineInput(inlineInput);
      return;
    }

    const slot = e.target.closest('.otp__slot');
    if (!slot) return;
    const digits = (slot.value || '').replace(/\D/g, '');
    const slots = Array.from(contactSection.querySelectorAll('.otp__slot'));
    const idx = slots.indexOf(slot);

    if (digits.length > 1) {
      for (let i = 0; i < slots.length - idx && i < digits.length; i++) {
        slots[idx + i].value = digits[i];
      }
      const nextIdx = Math.min(idx + digits.length, slots.length - 1);
      slots[nextIdx].focus();
    } else {
      slot.value = digits;
      if (digits.length === 1 && idx >= 0 && idx < slots.length - 1) {
        slots[idx + 1].focus();
      }
    }
    syncOtpCode(contactSection);
  });

  contactSection.addEventListener('keydown', (e) => {
    const slot = e.target.closest('.otp__slot');
    if (!slot) return;
    const slots = Array.from(contactSection.querySelectorAll('.otp__slot'));
    const idx = slots.indexOf(slot);

    if (e.key === 'Backspace' && !slot.value && idx > 0) {
      slots[idx - 1].focus();
      slots[idx - 1].value = '';
      syncOtpCode(contactSection);
      e.preventDefault();
    } else if (e.key === 'ArrowLeft' && idx > 0) {
      slots[idx - 1].focus();
      e.preventDefault();
    } else if (e.key === 'ArrowRight' && idx < slots.length - 1) {
      slots[idx + 1].focus();
      e.preventDefault();
    }
  });

  contactSection.addEventListener('paste', (e) => {
    const slot = e.target.closest('.otp__slot');
    if (!slot) return;
    const text = (e.clipboardData || window.clipboardData)?.getData('text') || '';
    const digits = text.replace(/\D/g, '').slice(0, 6);
    if (!digits) return;
    e.preventDefault();
    const slots = Array.from(contactSection.querySelectorAll('.otp__slot'));
    for (let i = 0; i < slots.length; i++) {
      slots[i].value = digits[i] || '';
    }
    const focusIdx = Math.min(digits.length, slots.length - 1);
    slots[focusIdx].focus();
    syncOtpCode(contactSection);
  });
})();
