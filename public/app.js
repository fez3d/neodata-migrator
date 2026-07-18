(function () {
  var overlay = document.getElementById("busy-overlay");
  var statusEl = document.getElementById("busy-status");
  var detailEl = document.getElementById("busy-detail");
  if (!overlay || !statusEl) return;

  var downloadPoll = null;

  function clearCookie(name) {
    document.cookie = name + "=; path=/; max-age=0; SameSite=Lax";
  }

  function cookieValue(name) {
    var prefix = name + "=";
    var parts = document.cookie.split("; ");
    for (var i = 0; i < parts.length; i++) {
      if (parts[i].indexOf(prefix) === 0) {
        return decodeURIComponent(parts[i].slice(prefix.length));
      }
    }
    return null;
  }

  function showBusy(status, detail) {
    statusEl.textContent = status;
    if (detailEl) {
      detailEl.textContent = detail || "";
      detailEl.hidden = !detail;
    }
    overlay.hidden = false;
    document.body.setAttribute("aria-busy", "true");
    document.body.classList.add("is-busy");
  }

  function hideBusy() {
    if (downloadPoll) {
      clearInterval(downloadPoll);
      downloadPoll = null;
    }
    overlay.hidden = true;
    document.body.removeAttribute("aria-busy");
    document.body.classList.remove("is-busy");
  }

  function waitForDownload(token) {
    var started = Date.now();
    var maxWait = 10 * 60 * 1000;

    downloadPoll = setInterval(function () {
      var done = cookieValue("neodata_download");
      if (done === token) {
        clearCookie("neodata_download");
        clearInterval(downloadPoll);
        downloadPoll = null;
        statusEl.textContent = "Descarga lista";
        if (detailEl) {
          detailEl.textContent = "Actualizando la página…";
          detailEl.hidden = false;
        }
        window.location.href = "/";
        return;
      }

      if (Date.now() - started > maxWait) {
        hideBusy();
        window.location.href = "/";
      }
    }, 400);
  }

  var submitting = false;

  var uploadForm = document.querySelector(".upload-form");
  if (uploadForm) {
    uploadForm.addEventListener("submit", function (event) {
      var fileInput = uploadForm.querySelector('input[type="file"]');
      if (fileInput && !fileInput.files.length) return;
      if (submitting) {
        event.preventDefault();
        return;
      }
      submitting = true;

      showBusy(
        "Leyendo obras…",
        "Extrayendo tablas del archivo. Esto puede tardar varios segundos."
      );
    });
  }

  var obrasForm = document.querySelector(".obras-form");
  if (obrasForm) {
    obrasForm.addEventListener("submit", function (event) {
      var checked = obrasForm.querySelectorAll('input[name="obras[]"]:checked');
      if (!checked.length) return;
      if (submitting) {
        event.preventDefault();
        return;
      }
      submitting = true;

      var token =
        String(Date.now()) + "-" + Math.random().toString(36).slice(2, 10);
      var tokenInput = obrasForm.querySelector('input[name="download_token"]');
      if (!tokenInput) {
        tokenInput = document.createElement("input");
        tokenInput.type = "hidden";
        tokenInput.name = "download_token";
        obrasForm.appendChild(tokenInput);
      }
      tokenInput.value = token;

      showBusy(
        "Migrando y preparando descarga…",
        "No cierres esta página. La descarga empezará sola al terminar."
      );

      waitForDownload(token);
    });
  }

  // Si quedó un cookie de una descarga previa, límpialo.
  if (cookieValue("neodata_download")) {
    clearCookie("neodata_download");
  }
})();
