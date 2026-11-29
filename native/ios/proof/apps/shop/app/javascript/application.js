import "@hotwired/turbo-rails"

const say = () => {
  const here = document.querySelector("#script")
  if (here) here.textContent = "The script is here"
}
document.addEventListener("turbo:load", say)
say()
